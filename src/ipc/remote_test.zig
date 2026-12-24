//! The phone remote server end to end: the real server core (remote_core.zig) listens on 127.0.0.1, a fake host stands in for
//! the windows and agents, and the test talks HTTP and WebSocket to it over real sockets. Loopback only; the port is a test port.
const std = @import("std");
const core = @import("remote_core.zig");
const types = @import("remote_types.zig");
const proto = @import("protocol.zig");
const sys = @import("sys.zig");
const config = @import("../app/config.zig");
const paths = @import("../app/paths.zig");
const rh = @import("../model/rhttp.zig");
const ansi = @import("remote_ansi.zig");

const gpa = std.testing.allocator;
const test_port: u16 = 47981;
const up_port: u16 = 47982;

// The fake host

var cfg: config.Config = undefined;
var typed: [8][200]u8 = undefined;
var typed_len: [8]usize = @splat(0);
var typed_n: usize = 0;
var keys_n: usize = 0;
var last_key: types.Key = .enter;
var answered: ?bool = null;
var asked: u32 = 0;
var screen_text: [200]u8 = undefined;
var screen_len: usize = 0;
var ui_changes: usize = 0;
var committed_off = false;

fn hCfg() *const config.Config {
    return &cfg;
}
fn hOnMain(ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void {
    work(ctx);
}
var after_calls = std.atomic.Value(u32).init(0);
/// Like the Mac's: `work` runs once, `ms` later (here on a short-lived thread).
fn hOnMainAfter(ms: u64, ctx: ?*anyopaque, work: *const fn (?*anyopaque) callconv(.c) void) void {
    _ = after_calls.fetchAdd(1, .acq_rel);
    // Long waits (the 60 s ! timeout) never fire inside a test run, as before.
    if (ms > 5000) return;
    const T = struct {
        fn run(m: u64, c: ?*anyopaque, w: *const fn (?*anyopaque) callconv(.c) void) void {
            _ = sys.usleep(@intCast(m * 1000));
            w(c);
        }
    };
    if (std.Thread.spawn(.{}, T.run, .{ ms, ctx, work })) |t| t.detach() else |_| {}
}
fn hLog(_: []const u8) void {}
fn hHook(_: ?*const fn () void) void {}

extern "c" fn getpgrp() c_int;

fn makeRow(tab: u64, agent: types.Agent, state: types.State, title: []const u8) types.Row {
    var r = types.Row{ .uid = 1, .tab = tab, .pane = tab, .agent = agent, .state = state, .secs = 12, .pgid = getpgrp() };
    r.title_len = types.put(&r.title, title);
    r.folder_len = types.put(&r.folder, "/Users/test/project");
    if (agent == .claude) r.login_len = types.put(&r.login, "own");
    if (state == .needs) r.approval_len = @intCast(types.put(&r.approval, "Do you want to make this edit?\n1. Yes\n2. No"));
    return r;
}

fn hCollect(a: std.mem.Allocator, _: bool) []types.Row {
    const rows = a.alloc(types.Row, 2) catch return &.{};
    rows[0] = makeRow(1, .claude, .needs, "api work");
    rows[1] = makeRow(2, .shell, .none, "shell");
    return rows;
}
fn hRowFor(_: u64, tab: u64, _: bool) ?types.Row {
    return switch (tab) {
        1 => makeRow(1, .claude, .needs, "api work"),
        2 => makeRow(2, .shell, .none, "shell"),
        else => null,
    };
}
var dumps_taken: usize = 0;
var dump_wrong = false;
var test_bg: ansi.Rgb = .{ 0x11, 0x22, 0x33 };
var dump_works = true;
/// The test host's screen: `screen_text` is the VT dump (what Ghostty writes), its plain read is the same text without escapes.
fn hScreenRaw(a: std.mem.Allocator, _: u64, tab: u64, want_vt: bool, skip_hash: u64) ?types.RawScreen {
    if (tab != 1 and tab != 2) return null;
    const text = screen_text[0..screen_len];
    var raw = types.RawScreen{ .plain = ansi.strip(a, text) catch return null };
    raw.theme.bg = test_bg;
    raw.hash = types.screenKey(raw.plain, &raw.theme);
    raw.same = skip_hash != 0 and raw.hash == skip_hash;
    if (want_vt and !raw.same) {
        raw.tried = true;
        dumps_taken += 1;
        if (dump_works) raw.vt = a.dupe(u8, if (dump_wrong) "something else\n" else text) catch null;
    }
    return raw;
}
fn hTypeInto(_: u64, _: u64, text: []const u8, _: bool) bool {
    if (typed_n < typed.len) {
        @memcpy(typed[typed_n][0..text.len], text);
        typed_len[typed_n] = text.len;
        typed_n += 1;
    }
    return true;
}
fn hPressKey(_: u64, _: u64, k: types.Key) bool {
    keys_n += 1;
    last_key = k;
    return true;
}
var wheeled: i32 = 0;
/// Tab 1 (the agent) takes the mouse here, tab 2 (the shell) does not.
fn hWheel(_: u64, tab: u64, ticks: i32) bool {
    if (tab != 1) return false;
    wheeled += ticks;
    return true;
}
fn hAnswer(_: u64, _: u64, allow: bool, _: u8, question: []const u8) types.Answer {
    if (!std.mem.eql(u8, question, "Edit a.zig?")) return .not_waiting;
    answered = allow;
    return .ok;
}
fn hAccounts(_: std.mem.Allocator, o: *proto.Out) void {
    o.raw("{\"accounts\":[],\"sessions\":[],\"awake\":\"test\"}") catch {};
}
fn hTheme(o: *proto.Out) void {
    o.raw("{\"dark\":{\"ground\":\"#0d1017\"}}") catch {};
}
fn hAsk(id: u32) void {
    asked = id;
}
var new_n: usize = 0;
var new_agent: types.Agent = .shell;
var new_cwd: [1024]u8 = undefined;
var new_cwd_len: usize = 0;
fn hNew(agent: types.Agent, cwd: []const u8) bool {
    new_n += 1;
    new_agent = agent;
    @memcpy(new_cwd[0..cwd.len], cwd);
    new_cwd_len = cwd.len;
    return cwd.len > 0;
}
fn hFolders(_: std.mem.Allocator, o: *proto.Out) void {
    o.raw("[\"/tmp\"]") catch {};
}
fn hUi() void {
    ui_changes += 1;
}
fn hCommit(key: []const u8, value: []const u8) void {
    if (std.mem.eql(u8, key, "remote-enabled") and std.mem.eql(u8, value, "false")) committed_off = true;
}

fn setScreen(t: []const u8) void {
    @memcpy(screen_text[0..t.len], t);
    screen_len = t.len;
}

// A small HTTP client over loopback

fn connectTo(port: u16) ?c_int {
    const fd = sys.socket(sys.AF_INET, sys.SOCK_STREAM, 0);
    if (fd < 0) return null;
    const addr = sys.loopback(port);
    if (sys.connect(fd, &addr, @sizeOf(sys.SockAddrIn)) != 0) {
        _ = sys.close(fd);
        return null;
    }
    return fd;
}

fn readAllFrom(fd: c_int, out: *std.ArrayList(u8)) void {
    var buf: [4096]u8 = undefined;
    while (true) {
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.poll(&pfd, 1, 5000) <= 0) return;
        const n = sys.read(fd, &buf, buf.len);
        if (n <= 0) return;
        out.appendSlice(gpa, buf[0..@intCast(n)]) catch return;
    }
}

const Resp = struct {
    raw: []u8,
    fn deinit(self: Resp) void {
        gpa.free(self.raw);
    }
    fn status(self: Resp) u16 {
        return std.fmt.parseInt(u16, self.raw[9..12], 10) catch 0;
    }
    fn body(self: Resp) []const u8 {
        const i = std.mem.indexOf(u8, self.raw, "\r\n\r\n") orelse return "";
        return self.raw[i + 4 ..];
    }
    fn has(self: Resp, needle: []const u8) bool {
        return std.mem.indexOf(u8, self.raw, needle) != null;
    }
    fn headersHave(self: Resp, needle: []const u8) bool {
        const i = std.mem.indexOf(u8, self.raw, "\r\n\r\n") orelse return false;
        return std.mem.indexOf(u8, self.raw[0..i], needle) != null;
    }
};

fn request(port: u16, method: []const u8, path: []const u8, host: []const u8, extra: []const u8, body: []const u8) !Resp {
    const fd = connectTo(port) orelse return error.NoConnect;
    defer _ = sys.close(fd);
    var req: std.ArrayList(u8) = .empty;
    defer req.deinit(gpa);
    try req.print(gpa, "{s} {s} HTTP/1.1\r\nHost: {s}\r\n{s}Content-Length: {d}\r\n\r\n{s}", .{ method, path, host, extra, body.len, body });
    if (!sys.writeAll(fd, req.items)) return error.WriteFailed;
    var out: std.ArrayList(u8) = .empty;
    readAllFrom(fd, &out);
    return .{ .raw = try out.toOwnedSlice(gpa) };
}

fn localHost(buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "127.0.0.1:{d}", .{test_port}) catch "";
}

fn get(path: []const u8, cookie: []const u8) !Resp {
    var hb: [40]u8 = undefined;
    var eb: [160]u8 = undefined;
    const extra = if (cookie.len > 0) try std.fmt.bufPrint(&eb, "Cookie: {s}\r\n", .{cookie}) else "";
    return request(test_port, "GET", path, localHost(&hb), extra, "");
}

fn post(path: []const u8, cookie: []const u8, body: []const u8, origin_ok: bool) !Resp {
    var hb: [40]u8 = undefined;
    var eb: [320]u8 = undefined;
    const host = localHost(&hb);
    const extra = try std.fmt.bufPrint(&eb, "Content-Type: application/json\r\n{s}{s}{s}{s}", .{
        if (cookie.len > 0) "Cookie: " else "",
        cookie,
        if (cookie.len > 0) "\r\n" else "",
        if (origin_ok) "Origin: http://127.0.0.1:47981\r\n" else "Origin: http://evil.example\r\n",
    });
    return request(test_port, "POST", path, host, extra, body);
}

fn cookieOf(r: Resp, out: []u8) []const u8 {
    const i = std.mem.indexOf(u8, r.raw, "Set-Cookie: ") orelse return "";
    const rest = r.raw[i + 12 ..];
    const e = std.mem.indexOfScalar(u8, rest, ';') orelse return "";
    @memcpy(out[0..e], rest[0..e]);
    return out[0..e];
}

fn jsonString(body: []const u8, key: []const u8, out: []u8) []const u8 {
    var kb: [40]u8 = undefined;
    const k = std.fmt.bufPrint(&kb, "\"{s}\":\"", .{key}) catch return "";
    const i = std.mem.indexOf(u8, body, k) orelse return "";
    const rest = body[i + k.len ..];
    const e = std.mem.indexOfScalar(u8, rest, '"') orelse return "";
    @memcpy(out[0..e], rest[0..e]);
    return out[0..e];
}

fn jsonNumber(body: []const u8, key: []const u8) u32 {
    var kb: [40]u8 = undefined;
    const k = std.fmt.bufPrint(&kb, "\"{s}\":", .{key}) catch return 0;
    const i = std.mem.indexOf(u8, body, k) orelse return 0;
    var e = i + k.len;
    while (e < body.len and std.ascii.isDigit(body[e])) e += 1;
    return std.fmt.parseInt(u32, body[i + k.len .. e], 10) catch 0;
}

// WebSocket client

fn wsConnect(cookie: []const u8) ?c_int {
    const fd = connectTo(test_port) orelse return null;
    var req: [512]u8 = undefined;
    const r = std.fmt.bufPrint(&req, "GET /ws HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nOrigin: http://127.0.0.1:{d}\r\nCookie: {s}\r\n\r\n", .{ test_port, test_port, cookie }) catch return null;
    if (!sys.writeAll(fd, r)) return null;
    var head: [512]u8 = undefined;
    var n: usize = 0;
    while (std.mem.indexOf(u8, head[0..n], "\r\n\r\n") == null) {
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.poll(&pfd, 1, 3000) <= 0) return null;
        const k = sys.read(fd, head[n..].ptr, head.len - n);
        if (k <= 0) return null;
        n += @intCast(k);
    }
    if (std.mem.indexOf(u8, head[0..n], "101 Switching Protocols") == null) return null;
    if (std.mem.indexOf(u8, head[0..n], "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") == null) return null;
    return fd;
}

fn wsSendText(fd: c_int, text: []const u8) void {
    var f: [300]u8 = undefined;
    f[0] = 0x81;
    f[1] = 0x80 | @as(u8, @intCast(text.len));
    const mask = [4]u8{ 1, 2, 3, 4 };
    @memcpy(f[2..6], &mask);
    for (text, 0..) |c, i| f[6 + i] = c ^ mask[i & 3];
    _ = sys.writeAll(fd, f[0 .. 6 + text.len]);
}

/// The next server frame's text (owned), or null on timeout.
fn wsRead(fd: c_int, ms: c_int) ?[]u8 {
    var hdr: [4]u8 = undefined;
    if (!readExact(fd, hdr[0..2], ms)) return null;
    var len: usize = hdr[1] & 0x7f;
    if (len == 126) {
        if (!readExact(fd, hdr[2..4], ms)) return null;
        len = std.mem.readInt(u16, hdr[2..4], .big);
    }
    const buf = gpa.alloc(u8, len) catch return null;
    if (!readExact(fd, buf, ms)) {
        gpa.free(buf);
        return null;
    }
    return buf;
}

fn readExact(fd: c_int, buf: []u8, ms: c_int) bool {
    var got: usize = 0;
    while (got < buf.len) {
        var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.poll(&pfd, 1, ms) <= 0) return false;
        const n = sys.read(fd, buf[got..].ptr, buf.len - got);
        if (n <= 0) return false;
        got += @intCast(n);
    }
    return true;
}

// A tiny dev server for the proxy

var up_stop = std.atomic.Value(bool).init(false);
var up_fd: c_int = -1;
var up_cookie_seen = std.atomic.Value(bool).init(false);

fn upstreamMain() void {
    while (!up_stop.load(.acquire)) {
        var pfd = [_]sys.PollFd{.{ .fd = up_fd, .events = sys.POLLIN, .revents = 0 }};
        if (sys.poll(&pfd, 1, 100) <= 0) continue;
        const c = sys.accept(up_fd, null, null);
        if (c < 0) continue;
        var buf: [4096]u8 = undefined;
        var n: usize = 0;
        while (std.mem.indexOf(u8, buf[0..n], "\r\n\r\n") == null and n < buf.len) {
            var p2 = [_]sys.PollFd{.{ .fd = c, .events = sys.POLLIN, .revents = 0 }};
            if (sys.poll(&p2, 1, 2000) <= 0) break;
            const k = sys.read(c, buf[n..].ptr, buf.len - n);
            if (k <= 0) break;
            n += @intCast(k);
        }
        const req = buf[0..n];
        if (std.mem.indexOf(u8, req, "Upgrade: websocket") != null) {
            _ = sys.writeAll(c, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n");
            var d: [64]u8 = undefined;
            var p3 = [_]sys.PollFd{.{ .fd = c, .events = sys.POLLIN, .revents = 0 }};
            if (sys.poll(&p3, 1, 3000) > 0) {
                const k = sys.read(c, &d, d.len);
                if (k > 0) {
                    _ = sys.writeAll(c, "pong:");
                    _ = sys.writeAll(c, d[0..@intCast(k)]);
                }
            }
            _ = sys.close(c);
            continue;
        }
        if (std.mem.indexOf(u8, req, "ookie:") != null or std.mem.indexOf(u8, req, "uthorization:") != null) up_cookie_seen.store(true, .release);
        const resp: []const u8 = if (std.mem.startsWith(u8, req, "GET /redir "))
            "HTTP/1.0 302 Found\r\nLocation: http://127.0.0.1:47982/landed\r\nSet-Cookie: sid=1; Path=/; Domain=localhost\r\n\r\n"
        else if (std.mem.startsWith(u8, req, "GET /away "))
            "HTTP/1.0 302 Found\r\nLocation: http://evil.example/steal\r\n\r\n"
        else if (std.mem.startsWith(u8, req, "GET /plain "))
            "HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello"
        else
            "HTTP/1.0 200 OK\r\nContent-Type: text/html\r\n\r\n<!doctype html><html><head><title>dev</title></head><body><a href=\"next\">next</a></body></html>";
        _ = sys.writeAll(c, resp);
        _ = sys.close(c);
    }
}

fn startUpstream() !std.Thread {
    const fd = sys.socket(sys.AF_INET, sys.SOCK_STREAM, 0);
    if (fd < 0) return error.Socket;
    const one: c_int = 1;
    _ = sys.setsockopt(fd, sys.SOL_SOCKET, sys.SO_REUSEADDR, &one, @sizeOf(c_int));
    const addr = sys.loopback(up_port);
    if (sys.bind(fd, &addr, @sizeOf(sys.SockAddrIn)) != 0 or sys.listen(fd, 8) != 0) return error.Bind;
    up_fd = fd;
    up_stop.store(false, .release);
    return std.Thread.spawn(.{}, upstreamMain, .{});
}

fn stopUpstream(t: std.Thread) void {
    up_stop.store(true, .release);
    t.join();
    _ = sys.close(up_fd);
}

// The test

fn setup() !void {
    paths.setOverride("/Users/rohit/Developer/tmp/remote-test");
    paths.makeParents("/Users/rohit/Developer/tmp/remote-test/support/x");
    _ = std.c.unlink("/Users/rohit/Developer/tmp/remote-test/support/remote-devices.txt");
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = true\nremote-tailscale-run = false\nremote-port = 47981\nremote-mac-approval = true\nremote-readonly-default = true\n");
    setScreen("claude says hi\n\x1b[32m! git status\x1b[0m\n");
    core.init(.{
        .cfg = hCfg,
        .test_mode = false,
        .onMain = hOnMain,
        .onMainAfter = hOnMainAfter,
        .log = hLog,
        .setOutputHook = hHook,
        .collect = hCollect,
        .rowFor = hRowFor,
        .screenRaw = hScreenRaw,
        .typeInto = hTypeInto,
        .pressKey = hPressKey,
        .wheel = hWheel,
        .answerApproval = hAnswer,
        .accountsJson = hAccounts,
        .themeJson = hTheme,
        .askBang = hAsk,
        .uiChanged = hUi,
        .newSession = hNew,
        .foldersJson = hFolders,
        .commit = hCommit,
    });
    core.sync();
}

test "the phone remote end to end over loopback: pairing, auth, read-only, input, approval, bang, websocket, proxy, kill" {
    defer paths.override = null;
    try setup();
    const snap = core.snapshot();
    try std.testing.expect(snap.listening and !snap.bind_failed);
    try std.testing.expectEqual(test_port, snap.port);

    // The page is served without a login, and carries a strict policy.
    {
        const r = try get("/", "");
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 200), r.status());
        try std.testing.expect(r.has("MeowTerm Remote"));
        try std.testing.expect(r.headersHave("Content-Security-Policy: default-src 'none'"));
        try std.testing.expect(r.headersHave("X-Frame-Options: DENY"));
    }
    // No cookie: nothing but the page. A foreign Host name is refused before anything else.
    {
        const r = try get("/api/sessions", "");
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 401), r.status());
        const w = try request(test_port, "GET", "/", "evil.example", "", "");
        defer w.deinit();
        try std.testing.expectEqual(@as(u16, 403), w.status());
        const x = try request(test_port, "GET", "/", "127.0.0.1.evil.example", "", "");
        defer x.deinit();
        try std.testing.expectEqual(@as(u16, 403), x.status());
    }
    // Pairing: a wrong code fails, the right one works once, the cookie is hardened.
    const pair = core.issuePairing().?;
    var cookie_buf: [128]u8 = undefined;
    var cookie: []const u8 = "";
    {
        const bad = try post("/api/pair", "", "{\"token\":\"00000000000000000000000000000000\",\"name\":\"x\"}", true);
        defer bad.deinit();
        try std.testing.expectEqual(@as(u16, 401), bad.status());
        var bb: [160]u8 = undefined;
        const body = try std.fmt.bufPrint(&bb, "{{\"token\":\"{s}\",\"name\":\"Test <phone>\"}}", .{pair.code});
        const evil = try post("/api/pair", "", body, false);
        defer evil.deinit();
        try std.testing.expectEqual(@as(u16, 403), evil.status());
        const ok = try post("/api/pair", "", body, true);
        defer ok.deinit();
        try std.testing.expectEqual(@as(u16, 200), ok.status());
        try std.testing.expect(ok.headersHave("HttpOnly"));
        try std.testing.expect(ok.headersHave("Secure"));
        try std.testing.expect(ok.headersHave("SameSite=Strict"));
        cookie = cookieOf(ok, &cookie_buf);
        try std.testing.expect(std.mem.startsWith(u8, cookie, "mt_dev="));
        try std.testing.expectEqual(@as(usize, 7 + 8 + 1 + 64), cookie.len);
        const again = try post("/api/pair", "", body, true);
        defer again.deinit();
        try std.testing.expectEqual(@as(u16, 401), again.status());
    }
    // The device file holds a hash, never the token.
    {
        const tok = cookie[7 + 9 ..];
        const file = paths.readAll(gpa, "/Users/rohit/Developer/tmp/remote-test/support/remote-devices.txt") orelse return error.NoDeviceFile;
        defer gpa.free(file);
        try std.testing.expect(std.mem.indexOf(u8, file, tok) == null);
        try std.testing.expect(std.mem.indexOf(u8, file, "Test phone") != null or std.mem.indexOf(u8, file, "Test") != null);
    }
    var id_buf: [8]u8 = undefined;
    @memcpy(&id_buf, cookie[7..15]);

    // A paired phone is read-only until the Mac turns Input on.
    {
        const me = try get("/api/me", cookie);
        defer me.deinit();
        // The page takes the colours of the Mac from here.
        try std.testing.expect(me.has("\"theme\":{\"dark\":{\"ground\":\"#0d1017\"}}"));
        try std.testing.expectEqual(@as(u16, 200), me.status());
        try std.testing.expect(me.has("\"input\":false"));
        const list = try get("/api/sessions", cookie);
        defer list.deinit();
        try std.testing.expect(list.has("api work") and list.has("Do you want to make this edit?"));
        const sess = try get("/api/session?key=1.1", cookie);
        defer sess.deinit();
        try std.testing.expect(sess.has("claude says hi"));
        try std.testing.expect(sess.has("git status")); // the chip from the screen text of an agent without a transcript
        try std.testing.expect(sess.has("\"theme\":{\"bg\":\"#112233\"")); // the Mac terminal's colours travel with the screen
        try std.testing.expect(sess.has("\\u001b[0;38;2;78;154;6m! git status")); // the dump's colours reach the phone as RGB, the chip finder does not see them
        try std.testing.expect(sess.has("\"col\":true"));
        try std.testing.expect(sess.has("\"chips\":[{\"cmd\":\"git status\""));
        const lg = try get("/api/logo/claude.svg", cookie);
        defer lg.deinit();
        try std.testing.expectEqual(@as(u16, 200), lg.status());
        try std.testing.expect(lg.has("<svg") and lg.has("#D97757"));
        const lk = try get("/api/logo/kiro.svg", cookie);
        defer lk.deinit();
        try std.testing.expect(lk.has("fill=\"#ffffff\"") and !lk.has("currentColor"));
        const l404 = try get("/api/logo/nope.svg", cookie);
        defer l404.deinit();
        try std.testing.expectEqual(@as(u16, 404), l404.status());
        const lno = try get("/api/logo/claude.svg", "");
        defer lno.deinit();
        try std.testing.expectEqual(@as(u16, 401), lno.status());
        const send = try post("/api/send", cookie, "{\"key\":\"1.1\",\"text\":\"hello\",\"enter\":true}", true);
        defer send.deinit();
        try std.testing.expectEqual(@as(u16, 403), send.status());
        try std.testing.expectEqual(@as(usize, 0), typed_n);
        const wh = try post("/api/wheel", cookie, "{\"key\":\"1.1\",\"lines\":1}", true);
        defer wh.deinit();
        try std.testing.expectEqual(@as(u16, 403), wh.status());
        const key = try post("/api/key", cookie, "{\"key\":\"1.1\",\"name\":\"esc\"}", true);
        defer key.deinit();
        try std.testing.expectEqual(@as(u16, 403), key.status());
        // View-only also covers the audit log and revoking another phone.
        const aud = try get("/api/audit", cookie);
        defer aud.deinit();
        try std.testing.expectEqual(@as(u16, 403), aud.status());
        const rvo = try post("/api/devices/revoke", cookie, "{\"id\":\"00000000\"}", true);
        defer rvo.deinit();
        try std.testing.expectEqual(@as(u16, 403), rvo.status());
        const bs = try post("/api/bang-status", cookie, "{\"id\":\"1\"}", true);
        defer bs.deinit();
        try std.testing.expectEqual(@as(u16, 403), bs.status());
        const no_cookie = try post("/api/send", "", "{\"key\":\"1.1\",\"text\":\"x\"}", true);
        defer no_cookie.deinit();
        try std.testing.expectEqual(@as(u16, 401), no_cookie.status());
        const cross = try post("/api/send", cookie, "{\"key\":\"1.1\",\"text\":\"x\"}", false);
        defer cross.deinit();
        try std.testing.expectEqual(@as(u16, 403), cross.status());
    }

    // Input on: text, keys and approvals reach the host; a "!" line must use the command sheet.
    core.setDeviceInput(&id_buf, true);
    {
        const send = try post("/api/send", cookie, "{\"key\":\"1.1\",\"text\":\"hello agent\",\"enter\":true}", true);
        defer send.deinit();
        try std.testing.expectEqual(@as(u16, 200), send.status());
        try std.testing.expectEqualStrings("hello agent", typed[0][0..typed_len[0]]);
        const bang_line = try post("/api/send", cookie, "{\"key\":\"1.1\",\"text\":\"!ls\"}", true);
        defer bang_line.deinit();
        try std.testing.expectEqual(@as(u16, 400), bang_line.status());
        const multi = try post("/api/send", cookie, "{\"key\":\"1.1\",\"text\":\"a\\nb\"}", true);
        defer multi.deinit();
        try std.testing.expectEqual(@as(u16, 400), multi.status());
        const shell = try post("/api/send", cookie, "{\"key\":\"1.2\",\"text\":\"ls\"}", true);
        defer shell.deinit();
        try std.testing.expectEqual(@as(u16, 400), shell.status());
        const key = try post("/api/key", cookie, "{\"key\":\"1.1\",\"name\":\"esc\"}", true);
        defer key.deinit();
        try std.testing.expectEqual(@as(u16, 200), key.status());
        try std.testing.expectEqual(types.Key.esc, last_key);
        // A swipe reaches a program that takes the mouse, clamped; a tab without one refuses it.
        const wh = try post("/api/wheel", cookie, "{\"key\":\"1.1\",\"lines\":-99}", true);
        defer wh.deinit();
        try std.testing.expectEqual(@as(u16, 200), wh.status());
        try std.testing.expectEqual(@as(i32, -10), wheeled);
        const wh_shell = try post("/api/wheel", cookie, "{\"key\":\"1.2\",\"lines\":1}", true);
        defer wh_shell.deinit();
        try std.testing.expectEqual(@as(u16, 409), wh_shell.status());
        // On a shell tab Return and Tab would run the prompt with no question: refused. An arrow key is fine.
        const shell_enter = try post("/api/key", cookie, "{\"key\":\"1.2\",\"name\":\"enter\"}", true);
        defer shell_enter.deinit();
        try std.testing.expectEqual(@as(u16, 400), shell_enter.status());
        const shell_up = try post("/api/key", cookie, "{\"key\":\"1.2\",\"name\":\"up\"}", true);
        defer shell_up.deinit();
        try std.testing.expectEqual(@as(u16, 200), shell_up.status());
        const bidi = try post("/api/bang", cookie, "{\"key\":\"1.1\",\"cmd\":\"ls \\u202e\"}", true);
        defer bidi.deinit();
        try std.testing.expectEqual(@as(u16, 400), bidi.status());
        const badkey = try post("/api/key", cookie, "{\"key\":\"1.1\",\"name\":\"rm\"}", true);
        defer badkey.deinit();
        try std.testing.expectEqual(@as(u16, 400), badkey.status());
        const ap = try post("/api/approve", cookie, "{\"key\":\"1.1\",\"allow\":false,\"asked\":\"Edit a.zig?\"}", true);
        defer ap.deinit();
        try std.testing.expectEqual(@as(u16, 200), ap.status());
        // Another question than the one on the Mac's screen, or none: nothing is answered.
        for ([_][]const u8{ "{\"key\":\"1.1\",\"allow\":true,\"asked\":\"Edit b.zig?\"}", "{\"key\":\"1.1\",\"allow\":true}" }) |old| {
            const late = try post("/api/approve", cookie, old, true);
            defer late.deinit();
            try std.testing.expectEqual(@as(u16, 409), late.status());
        }
        try std.testing.expectEqual(@as(?bool, false), answered);
    }

    // A "!" command waits for the Mac. Allow types it; Deny types nothing; a risky one asks even with the setting off.
    const before = typed_n;
    {
        const r = try post("/api/bang", cookie, "{\"key\":\"1.1\",\"cmd\":\"git status\"}", true);
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 200), r.status());
        try std.testing.expect(r.has("\"status\":\"waiting\""));
        const id = jsonNumber(r.body(), "id");
        try std.testing.expectEqual(id, asked);
        try std.testing.expectEqual(before, typed_n);
        try std.testing.expectEqual(core.BangState.sent, core.decide(id, true));
        try std.testing.expectEqualStrings("! git status", typed[typed_n - 1][0..typed_len[typed_n - 1]]);
        var ib: [20]u8 = undefined;
        const st = try post("/api/bang-status", cookie, try std.fmt.bufPrint(&ib, "{{\"id\":\"{d}\"}}", .{id}), true);
        defer st.deinit();
        try std.testing.expect(st.has("\"sent\""));
        try std.testing.expectEqual(core.BangState.failed, core.decide(id, true)); // answered once
        const shell = try post("/api/bang", cookie, "{\"key\":\"1.2\",\"cmd\":\"ls -la\"}", true);
        defer shell.deinit();
        try std.testing.expectEqual(core.BangState.sent, core.decide(jsonNumber(shell.body(), "id"), true));
        try std.testing.expectEqualStrings("ls -la", typed[typed_n - 1][0..typed_len[typed_n - 1]]); // a shell tab gets no "! "
    }
    {
        const n = typed_n;
        const r = try post("/api/bang", cookie, "{\"key\":\"1.1\",\"cmd\":\"rm -rf build\"}", true);
        defer r.deinit();
        try std.testing.expect(r.has("\"danger\":true"));
        try std.testing.expectEqual(core.BangState.denied, core.decide(jsonNumber(r.body(), "id"), false));
        try std.testing.expectEqual(n, typed_n);
        const ctl = try post("/api/bang", cookie, "{\"key\":\"1.1\",\"cmd\":\"ls\\nrm -rf /\"}", true);
        defer ctl.deinit();
        try std.testing.expectEqual(@as(u16, 400), ctl.status());
    }

    // Live updates: subscribe, get the sessions and the screen, then a change after an output nudge.
    {
        const fd = wsConnect(cookie) orelse return error.NoWebSocket;
        defer _ = sys.close(fd);
        wsSendText(fd, "{\"t\":\"sub\",\"key\":\"1.2\"}");
        var saw_sessions = false;
        var saw_screen = false;
        var tries: usize = 0;
        while (tries < 6 and !(saw_sessions and saw_screen)) : (tries += 1) {
            const f = wsRead(fd, 3000) orelse break;
            defer gpa.free(f);
            if (std.mem.indexOf(u8, f, "\"t\":\"sessions\"") != null and std.mem.indexOf(u8, f, "api work") != null) saw_sessions = true;
            if (std.mem.indexOf(u8, f, "\"t\":\"screen\"") != null and std.mem.indexOf(u8, f, "claude says hi") != null) saw_screen = true;
        }
        try std.testing.expect(saw_sessions and saw_screen);
        try std.testing.expectEqual(@as(u32, 1), core.snapshot().connected);
        setScreen("new output line\n");
        core.noteOutput();
        const f = wsRead(fd, 3000) orelse return error.NoPush;
        defer gpa.free(f);
        try std.testing.expect(std.mem.indexOf(u8, f, "new output line") != null);
    }

    // The proxy: only ports a tab owns, always 127.0.0.1, no phone cookie to the dev server, redirects stay inside.
    if (@import("../agent/fsutil.zig").exists("/usr/sbin/lsof")) {
        const t = try startUpstream();
        defer stopUpstream(t);
        const tk = try post("/api/proxy-ticket", cookie, "{\"port\":47982}", true);
        defer tk.deinit();
        try std.testing.expectEqual(@as(u16, 200), tk.status());
        var ub: [80]u8 = undefined;
        const url = jsonString(tk.body(), "url", &ub);
        try std.testing.expect(std.mem.startsWith(u8, url, "/p/47982/~"));
        const page = try get(url, "");
        defer page.deinit();
        try std.testing.expectEqual(@as(u16, 200), page.status());
        // A view-only phone reads through the proxy but sends nothing through it.
        core.setDeviceInput(&id_buf, false);
        {
            var hb: [40]u8 = undefined;
            const ro_post = try request(test_port, "POST", url, localHost(&hb), "", "x=1");
            defer ro_post.deinit();
            try std.testing.expectEqual(@as(u16, 403), ro_post.status());
            const ro_get = try get(url, "");
            defer ro_get.deinit();
            try std.testing.expectEqual(@as(u16, 200), ro_get.status());
        }
        core.setDeviceInput(&id_buf, true);
        var base: [120]u8 = undefined;
        try std.testing.expect(page.has(try std.fmt.bufPrint(&base, "<base href=\"{s}\">", .{url})));
        try std.testing.expect(page.headersHave("Content-Security-Policy: sandbox allow-scripts"));
        var rb: [120]u8 = undefined;
        const redir = try get(try std.fmt.bufPrint(&rb, "{s}redir", .{url}), "");
        defer redir.deinit();
        try std.testing.expectEqual(@as(u16, 302), redir.status());
        var lb: [160]u8 = undefined;
        try std.testing.expect(redir.headersHave(try std.fmt.bufPrint(&lb, "Location: /p/47982/~{s}/landed", .{url[10 .. url.len - 1]})));
        try std.testing.expect(redir.headersHave("Path=/p/47982/~"));
        var ab: [120]u8 = undefined;
        const away = try get(try std.fmt.bufPrint(&ab, "{s}away", .{url}), "");
        defer away.deinit();
        try std.testing.expect(!away.has("evil.example"));
        // The phone's cookie is not passed on; with the cookie alone the path works too.
        var pb: [64]u8 = undefined;
        const direct = try get(try std.fmt.bufPrint(&pb, "/p/47982/plain", .{}), cookie);
        defer direct.deinit();
        try std.testing.expectEqual(@as(u16, 200), direct.status());
        try std.testing.expectEqualStrings("hello", direct.body());
        try std.testing.expect(!up_cookie_seen.load(.acquire));
        // A WebSocket through the proxy is passed both ways.
        {
            const fd = connectTo(test_port) orelse return error.NoConnect;
            defer _ = sys.close(fd);
            var wb: [400]u8 = undefined;
            const wreq = try std.fmt.bufPrint(&wb, "GET {s}sock HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", .{ url, test_port });
            try std.testing.expect(sys.writeAll(fd, wreq));
            var hb: [200]u8 = undefined;
            var hn: usize = 0;
            while (std.mem.indexOf(u8, hb[0..hn], "\r\n\r\n") == null) {
                var pfd = [_]sys.PollFd{.{ .fd = fd, .events = sys.POLLIN, .revents = 0 }};
                try std.testing.expect(sys.poll(&pfd, 1, 3000) > 0);
                const k = sys.read(fd, hb[hn..].ptr, hb.len - hn);
                try std.testing.expect(k > 0);
                hn += @intCast(k);
            }
            try std.testing.expect(std.mem.indexOf(u8, hb[0..hn], "101 Switching Protocols") != null);
            try std.testing.expect(sys.writeAll(fd, "ping"));
            var echo: [9]u8 = undefined;
            try std.testing.expect(readExact(fd, &echo, 3000));
            try std.testing.expectEqualStrings("pong:ping", &echo);
        }
        // Refused: no login, a port no tab owns, the server's own port, a path that names another authority.
        const nologin = try get("/p/47982/plain", "");
        defer nologin.deinit();
        try std.testing.expectEqual(@as(u16, 401), nologin.status());
        const other = try get("/p/47983/plain", cookie);
        defer other.deinit();
        try std.testing.expectEqual(@as(u16, 404), other.status());
        const own = try get("/p/47981/", cookie);
        defer own.deinit();
        try std.testing.expectEqual(@as(u16, 404), own.status());
        const authority = try get("/p/47982//evil.example/x", cookie);
        defer authority.deinit();
        try std.testing.expectEqual(@as(u16, 400), authority.status());
        const wrong = try get("/p/47983/~aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/", "");
        defer wrong.deinit();
        try std.testing.expectEqual(@as(u16, 401), wrong.status());
        const tk2 = try post("/api/proxy-ticket", cookie, "{\"port\":47983}", true);
        defer tk2.deinit();
        try std.testing.expectEqual(@as(u16, 404), tk2.status());
    }

    // The audit log has the commands and never the cookie.
    {
        const a = try get("/api/audit", cookie);
        defer a.deinit();
        try std.testing.expect(a.has("bang-allowed") and a.has("git status") and a.has("bang-denied"));
        try std.testing.expect(!a.has(cookie[16..]));
    }

    // Revoking a phone ends its login at once, and the kill switch removes every phone and turns the switch off.
    {
        const rv = try post("/api/devices/revoke", cookie, "{\"id\":\"00000000\"}", true);
        defer rv.deinit();
        try std.testing.expectEqual(@as(u16, 404), rv.status());
    }
    {
        var bb: [160]u8 = undefined;
        const p2 = core.issuePairing().?;
        const body = try std.fmt.bufPrint(&bb, "{{\"token\":\"{s}\",\"name\":\"second\"}}", .{p2.code});
        const ok = try post("/api/pair", "", body, true);
        defer ok.deinit();
        try std.testing.expectEqual(@as(u16, 200), ok.status());
        var c2b: [128]u8 = undefined;
        const c2 = cookieOf(ok, &c2b);
        // A command the second phone left waiting on the Mac is answered No when it is revoked, and Allow later types nothing.
        core.setDeviceInput(c2[7..15], true);
        const waiting = try post("/api/bang", c2, "{\"key\":\"1.1\",\"cmd\":\"git status\"}", true);
        defer waiting.deinit();
        try std.testing.expect(waiting.has("\"status\":\"waiting\""));
        const wid = jsonNumber(waiting.body(), "id");
        const typed_before = typed_n;
        const gone = try post("/api/devices/revoke", cookie, try std.fmt.bufPrint(&bb, "{{\"id\":\"{s}\"}}", .{c2[7..15]}), true);
        defer gone.deinit();
        try std.testing.expectEqual(@as(u16, 200), gone.status());
        const after = try get("/api/me", c2);
        defer after.deinit();
        try std.testing.expectEqual(@as(u16, 401), after.status());
        try std.testing.expectEqual(core.BangState.denied, core.bangOf(wid).?.state);
        try std.testing.expectEqual(core.BangState.failed, core.decide(wid, true));
        try std.testing.expectEqual(typed_before, typed_n);
    }
    {
        const fd = wsConnect(cookie) orelse return error.NoWebSocket;
        defer _ = sys.close(fd);
        core.killSwitch();
        try std.testing.expect(committed_off);
        try std.testing.expectEqual(@as(u32, 0), core.snapshot().devices);
        const after = try get("/api/me", cookie);
        defer after.deinit();
        try std.testing.expectEqual(@as(u16, 401), after.status());
        // The socket of the revoked phone was closed by the server.
        try std.testing.expect(wsRead(fd, 2000) == null);
    }

    // Too many pairing tries are refused, then the server stops and the port is closed.
    {
        var got_429 = false;
        for (0..8) |_| {
            const r = try post("/api/pair", "", "{\"token\":\"11111111111111111111111111111111\"}", true);
            defer r.deinit();
            if (r.status() == 429) got_429 = true;
        }
        try std.testing.expect(got_429);
    }
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = false\n");
    core.sync();
    try std.testing.expect(!core.snapshot().listening);
    try std.testing.expect(connectTo(test_port) == null);
}

test "default settings: a new phone has input on and text, keys and ! lines are typed at once, even a risky one on a shell tab" {
    defer paths.override = null;
    try setup();
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = true\nremote-tailscale-run = false\nremote-port = 47981\n");
    try std.testing.expect(!cfg.remote_mac_approval and !cfg.remote_readonly_default);
    const pair = core.issuePairing().?;
    var bb: [160]u8 = undefined;
    const body = try std.fmt.bufPrint(&bb, "{{\"token\":\"{s}\",\"name\":\"p\"}}", .{pair.code});
    const ok = try post("/api/pair", "", body, true);
    defer ok.deinit();
    var cookie_buf: [128]u8 = undefined;
    const cookie = cookieOf(ok, &cookie_buf);
    const me = try get("/api/me", cookie);
    defer me.deinit();
    try std.testing.expect(me.has("\"input\":true") and me.has("\"mac_approval\":false"));
    // Add to Home Screen files are served with no cookie.
    const mf = try get("/manifest.webmanifest", "");
    defer mf.deinit();
    try std.testing.expect(mf.status() == 200 and mf.has("\"display\":\"standalone\""));
    const ic = try get("/apple-touch-icon.png", "");
    defer ic.deinit();
    try std.testing.expectEqual(@as(u16, 200), ic.status());
    const n = typed_n;
    const send = try post("/api/send", cookie, "{\"key\":\"1.2\",\"text\":\"ls\",\"enter\":true}", true);
    defer send.deinit();
    try std.testing.expectEqual(@as(u16, 200), send.status()); // a shell tab, no command sheet needed
    // An agent tab gets exactly the text sent: no "! " prefix, even for "/usage", "hi" or a line that starts with "!".
    for ([_][]const u8{ "/usage", "hi", "!ls" }) |line| {
        var tb: [96]u8 = undefined;
        const m = try std.fmt.bufPrint(&tb, "{{\"key\":\"1.1\",\"text\":\"{s}\",\"enter\":true}}", .{line});
        const t = try post("/api/send", cookie, m, true);
        defer t.deinit();
        try std.testing.expectEqual(@as(u16, 200), t.status());
        try std.testing.expectEqualStrings(line, typed[typed_n - 1][0..typed_len[typed_n - 1]]);
    }
    const enter = try post("/api/key", cookie, "{\"key\":\"1.2\",\"name\":\"enter\"}", true);
    defer enter.deinit();
    try std.testing.expectEqual(@as(u16, 200), enter.status());
    const r = try post("/api/bang", cookie, "{\"key\":\"1.2\",\"cmd\":\"rm -rf build\"}", true);
    defer r.deinit();
    try std.testing.expect(r.has("\"status\":\"sent\"") and r.has("\"danger\":false"));
    try std.testing.expectEqualStrings("rm -rf build", typed[typed_n - 1][0..typed_len[typed_n - 1]]);
    try std.testing.expect(typed_n > n);
    // New session: the options list the enabled agents (Codex is off by default) and the Mac's recent folders.
    const opt = try get("/api/new-options", cookie);
    defer opt.deinit();
    try std.testing.expect(opt.has("\"agents\":[\"claude\",\"kiro\",\"shell\"]") and opt.has("\"folders\":[\"/tmp\"]"));
    const noauth = try get("/api/new-options", "");
    defer noauth.deinit();
    try std.testing.expectEqual(@as(u16, 401), noauth.status());
    // Bad requests never reach the Mac: unknown or disabled agent, relative path, missing path, a file, control bytes.
    const bad = [_][]const u8{
        "{\"agent\":\"gpt\",\"folder\":\"/tmp\"}",
        "{\"agent\":\"codex\",\"folder\":\"/tmp\"}",
        "{\"agent\":\"claude\",\"folder\":\"tmp\"}",
        "{\"agent\":\"claude\",\"folder\":\"\"}",
        "{\"agent\":\"claude\",\"folder\":\"/no/such/folder-xyz\"}",
        "{\"agent\":\"claude\",\"folder\":\"/etc/hosts\"}",
        "{\"agent\":\"shell\",\"folder\":\"/tmp\\n\"}",
        "{\"folder\":\"/tmp\"}",
    };
    for (bad) |b| {
        const rr = try post("/api/new-session", cookie, b, true);
        defer rr.deinit();
        try std.testing.expectEqual(@as(u16, 400), rr.status());
    }
    try std.testing.expectEqual(@as(usize, 0), new_n);
    const good = try post("/api/new-session", cookie, "{\"agent\":\"kiro\",\"folder\":\"/tmp\"}", true);
    defer good.deinit();
    try std.testing.expectEqual(@as(u16, 200), good.status());
    try std.testing.expect(new_n == 1 and new_agent == .kiro);
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = false\n");
    core.sync();
}

test "the Phone button shows while the remote is off, no port opens, and the card state is off" {
    defer paths.override = null;
    try setup();
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = false\nremote-tailscale-run = false\nremote-port = 47981\n");
    core.sync();
    try std.testing.expect(core.chipNow().on);
    try std.testing.expectEqual(@as(@TypeOf(core.chipNow().state), .off), core.chipNow().state);
    const s = core.snapshot();
    try std.testing.expect(!s.listening and s.setup == .off);
    try std.testing.expect(connectTo(test_port) == null);
    // The chip setting still hides the button.
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = false\nremote-chip = false\n");
    try std.testing.expect(!core.chipNow().on);
    // With remote-tailscale-run off no Tailscale command can start.
    cfg = try config.parse(std.heap.page_allocator, "remote-tailscale-run = false\n");
    try std.testing.expect(!core.tsAction(.link));
}

test "the suggestions come from the assistant's last turn in the transcript, not from older turns or the user's own lines" {
    paths.makeParents("/Users/rohit/Developer/tmp/remote-test/x");
    const path = "/Users/rohit/Developer/tmp/remote-test/t.jsonl";
    const jsonl =
        \\{"type":"user","message":{"role":"user","content":"start"}}
        \\{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"old turn\n! echo old"}]}}
        \\{"type":"user","message":{"role":"user","content":"! echo mine"}}
        \\{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Try this:\n! git status\nAnd then:\n```\n! rm -rf build\n```"}]}}
        \\{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{}}]}}
        \\{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"! echo from-tool"}]}}
        \\{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Done. ! Important!"}]}}
    ;
    try std.testing.expect(paths.writeAll(path, jsonl));
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const text = core.lastTurnText(arena.allocator(), path).?;
    try std.testing.expect(std.mem.indexOf(u8, text, "git status") != null and std.mem.indexOf(u8, text, "rm -rf build") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "echo old") == null and std.mem.indexOf(u8, text, "echo mine") == null and std.mem.indexOf(u8, text, "from-tool") == null);
    var chips: [6]@import("../model/remote.zig").Chip = undefined;
    const n = @import("../model/remote.zig").detect(text, &chips);
    try std.testing.expectEqual(@as(usize, 2), n);
    try std.testing.expect(chips[1].risk);
}

// Not a check: with MEOWTERM_REMOTE_BROWSER=1 it serves the phone page from the fake host for a browser script to drive
// (scripts under ~/Developer/tmp), then ends when the file "stop" appears in the test folder or after two minutes.
test "serve the phone page for a browser script (only with MEOWTERM_REMOTE_BROWSER=1)" {
    if (std.c.getenv("MEOWTERM_REMOTE_BROWSER") == null) return;
    defer paths.override = null;
    try setup();
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = true\nremote-port = 47981\nremote-mac-approval = true\nremote-readonly-default = false\n");
    const t = try startUpstream();
    defer stopUpstream(t);
    var tries: usize = 0;
    while (tries < 1200) : (tries += 1) {
        // A fresh code on demand: the script writes "code" and reads "code.txt".
        if (std.c.access("/Users/rohit/Developer/tmp/remote-test/code", 0) == 0) {
            _ = std.c.unlink("/Users/rohit/Developer/tmp/remote-test/code");
            const p = core.issuePairing().?;
            _ = paths.writeAll("/Users/rohit/Developer/tmp/remote-test/code.txt", &p.code);
        }
        if (std.c.access("/Users/rohit/Developer/tmp/remote-test/stop", 0) == 0) break;
        _ = sys.usleep(100_000);
    }
}

fn pairPhone(buf: *[128]u8) ![]const u8 {
    const pair = core.issuePairing().?;
    var bb: [160]u8 = undefined;
    const body = try std.fmt.bufPrint(&bb, "{{\"token\":\"{s}\",\"name\":\"p\"}}", .{pair.code});
    const ok = try post("/api/pair", "", body, true);
    defer ok.deinit();
    return cookieOf(ok, buf);
}

test "new session: only a cookie, an Origin, Input on, a known agent and a real directory (symlinks and .. resolved) open a tab" {
    defer paths.override = null;
    try setup();
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = true\nremote-tailscale-run = false\nremote-port = 47981\n");
    defer {
        cfg = config.parse(std.heap.page_allocator, "remote-enabled = false\n") catch cfg;
        core.sync();
    }
    const root = "/Users/rohit/Developer/tmp/remote-test/ns";
    paths.makeParents(root ++ "/real/x");
    paths.makeParents(root ++ "/real/sub/x");
    _ = paths.writeAll(root ++ "/afile", "x");
    _ = std.c.unlink(root ++ "/link-dir");
    _ = std.c.unlink(root ++ "/link-file");
    _ = std.c.symlink(root ++ "/real", root ++ "/link-dir");
    _ = std.c.symlink(root ++ "/afile", root ++ "/link-file");
    var cb: [128]u8 = undefined;
    const cookie = try pairPhone(&cb);
    const n0 = new_n;
    const body = "{\"agent\":\"claude\",\"folder\":\"" ++ root ++ "/real\"}";
    // No cookie, a foreign Origin: refused before anything is looked at.
    {
        const r = try post("/api/new-session", "", body, true);
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 401), r.status());
        const o = try post("/api/new-session", cookie, body, false);
        defer o.deinit();
        try std.testing.expectEqual(@as(u16, 403), o.status());
    }
    // A view-only phone cannot start one.
    {
        core.setDeviceInput(cookie[7..15], false);
        const r = try post("/api/new-session", cookie, body, true);
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 403), r.status());
        core.setDeviceInput(cookie[7..15], true);
    }
    // Paths that are not existing directories, after resolving: a symlink to a file, `..` out to a file, a 501-byte path.
    var long: [560]u8 = undefined;
    const lp = try std.fmt.bufPrint(&long, "{{\"agent\":\"shell\",\"folder\":\"/{s}\"}}", .{&@as([500]u8, @splat('a'))});
    for ([_][]const u8{
        "{\"agent\":\"shell\",\"folder\":\"" ++ root ++ "/link-file\"}",
        "{\"agent\":\"shell\",\"folder\":\"" ++ root ++ "/real/../afile\"}",
        "{\"agent\":\"shell\",\"folder\":\"" ++ root ++ "/real/sub/../../nope\"}",
        "{\"agent\":\"bash\",\"folder\":\"" ++ root ++ "/real\"}",
        "{\"agent\":\"shell\",\"folder\":\"" ++ root ++ "/real;rm -rf ~\"}",
        lp,
    }) |b| {
        const r = try post("/api/new-session", cookie, b, true);
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 400), r.status());
    }
    try std.testing.expectEqual(n0, new_n);
    // A symlink to a directory and a path with `..` are fine, and the host gets the resolved path, never the text sent.
    {
        const r = try post("/api/new-session", cookie, "{\"agent\":\"shell\",\"folder\":\"" ++ root ++ "/link-dir\"}", true);
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 200), r.status());
        try std.testing.expectEqualStrings(root ++ "/real", new_cwd[0..new_cwd_len]);
        try std.testing.expect(r.has("\"folder\":\"" ++ root ++ "/real\"")); // the phone is told the resolved path
        const d = try post("/api/new-session", cookie, "{\"agent\":\"claude\",\"folder\":\"" ++ root ++ "/real/sub/..\"}", true);
        defer d.deinit();
        try std.testing.expectEqual(@as(u16, 200), d.status());
        try std.testing.expectEqualStrings(root ++ "/real", new_cwd[0..new_cwd_len]);
        try std.testing.expect(new_agent == .claude);
    }
    // A folder that can be entered but not listed (mode --x) is a folder.
    {
        paths.makeParents(root ++ "/xonly/x");
        _ = std.c.chmod(root ++ "/xonly", 0o100);
        defer _ = std.c.chmod(root ++ "/xonly", 0o700);
        const r = try post("/api/new-session", cookie, "{\"agent\":\"shell\",\"folder\":\"" ++ root ++ "/xonly\"}", true);
        defer r.deinit();
        try std.testing.expectEqual(@as(u16, 200), r.status());
    }
    // At most 6 tabs a minute: three were opened, three more pass, the next is refused.
    var codes: [4]u16 = undefined;
    for (&codes) |*c| {
        const r = try post("/api/new-session", cookie, body, true);
        defer r.deinit();
        c.* = r.status();
    }
    try std.testing.expectEqualSlices(u16, &.{ 200, 200, 200, 429 }, &codes);
    // The logos need the cookie, and may be kept by the phone.
    {
        const no = try get("/api/logo/kiro.svg", "");
        defer no.deinit();
        try std.testing.expectEqual(@as(u16, 401), no.status());
        const yes = try get("/api/logo/codex.svg", cookie);
        defer yes.deinit();
        try std.testing.expectEqual(@as(u16, 200), yes.status());
        try std.testing.expect(yes.headersHave("Cache-Control: private, max-age=86400") and !yes.headersHave("no-store"));
        const api = try get("/api/me", cookie);
        defer api.deinit();
        try std.testing.expect(api.headersHave("Cache-Control: no-store"));
    }
}

test "colours: a held-back dump serves the last coloured screen, then one trailing refresh colours the new text; a failed dump says so" {
    defer paths.override = null;
    try setup();
    cfg = try config.parse(std.heap.page_allocator, "remote-enabled = true\nremote-tailscale-run = false\nremote-port = 47981\n");
    defer {
        dump_works = true;
        dump_wrong = false;
        test_bg = .{ 0x11, 0x22, 0x33 };
        cfg = config.parse(std.heap.page_allocator, "remote-enabled = false\n") catch cfg;
        core.sync();
    }
    var cb: [128]u8 = undefined;
    const cookie = try pairPhone(&cb);
    _ = sys.usleep(400_000); // past any gap left by earlier tests
    setScreen("one \x1b[31mred\x1b[0m\n");
    const d0 = dumps_taken;
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true") and r.has("38;2;204;0;0mred"));
        try std.testing.expectEqual(d0 + 1, dumps_taken);
    }
    // The same text again: no dump at all.
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true"));
        try std.testing.expectEqual(d0 + 1, dumps_taken);
    }
    // New text inside the gap: still coloured (the last coloured screen), no dump, and one refresh is scheduled.
    setScreen("two \x1b[32mgreen\x1b[0m\n");
    const a0 = after_calls.load(.acquire);
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true") and r.has("38;2;204;0;0mred"));
        try std.testing.expectEqual(d0 + 1, dumps_taken);
        try std.testing.expect(after_calls.load(.acquire) > a0);
    }
    _ = sys.usleep(300_000);
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true") and r.has("38;2;78;154;6mgreen"));
        try std.testing.expectEqual(d0 + 2, dumps_taken);
    }
    // An idle watched tab (same text) is not dumped again however long it waits, and no refresh is scheduled for it.
    _ = sys.usleep(1_200_000);
    {
        const a1 = after_calls.load(.acquire);
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true") and r.has("38;2;78;154;6mgreen"));
        try std.testing.expectEqual(d0 + 2, dumps_taken);
        try std.testing.expectEqual(a1, after_calls.load(.acquire));
    }
    // A theme change is a new screen: the same text is dumped again and coloured with the new theme.
    _ = sys.usleep(300_000);
    test_bg = .{ 0x22, 0x33, 0x44 };
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true") and r.has("#223344"));
        try std.testing.expectEqual(d0 + 3, dumps_taken);
    }
    // A dump that fails is reported as plain (col false), never passed off as coloured, and the same screen is not dumped again.
    dump_works = false;
    _ = sys.usleep(300_000);
    setScreen("three\n");
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":false") and r.has("three"));
        try std.testing.expectEqual(d0 + 4, dumps_taken);
    }
    _ = sys.usleep(300_000);
    {
        const a1 = after_calls.load(.acquire);
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":false"));
        try std.testing.expectEqual(d0 + 4, dumps_taken); // no retry for unchanged text
        try std.testing.expectEqual(a1, after_calls.load(.acquire));
    }
    // A mismatching dump (Ghostty wrote other text) counts the same way.
    dump_works = true;
    dump_wrong = true;
    _ = sys.usleep(300_000);
    setScreen("five\n");
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":false") and r.has("five"));
        try std.testing.expectEqual(d0 + 5, dumps_taken);
    }
    _ = sys.usleep(300_000);
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":false"));
        try std.testing.expectEqual(d0 + 5, dumps_taken);
    }
    // Once the text changes, the tab is tried again.
    dump_wrong = false;
    _ = sys.usleep(300_000);
    setScreen("four\n");
    {
        const r = try get("/api/session?key=1.2", cookie);
        defer r.deinit();
        try std.testing.expect(r.has("\"col\":true") and r.has("four"));
        try std.testing.expectEqual(d0 + 6, dumps_taken);
    }
}
