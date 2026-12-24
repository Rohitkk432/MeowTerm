//! The app's side of the control socket: the host the dispatcher (ops.zig) calls, the hop from a
//! connection thread to the main thread, the event bus and the tab tracker. Everything here that
//! touches a window runs on the main thread.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const ws = @import("../model/workspace.zig");
const window = @import("../ui/window.zig");
const themes = @import("../ui/themes.zig");
const runtime = @import("../ghostty/runtime.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const config = @import("../app/config.zig");
const paths = @import("../app/paths.zig");
const ops = @import("ops.zig");
const server = @import("server.zig");
const events = @import("events.zig");
const proto = @import("protocol.zig");
const client = @import("client.zig");
const notifyMod = @import("../app/notify.zig");
const agents = @import("../agent/manager.zig");
const historyMod = @import("../model/history.zig");
const sys = @import("sys.zig");
const crashlog = @import("../app/crashlog.zig");
const gpa = std.heap.c_allocator;
const testcmd = @import("../testing/testcmd.zig");
// The E2E commands exist only in a `-Dtest-mode` build; otherwise this is never compiled.
const testexec = if (u.test_mode) @import("../testing/testexec.zig") else struct {};
const Win = window.Win;
const Surface = surface_view.Surface;

var bus: events.Bus = undefined;
var tracker: events.Tracker = undefined;
var ready = false;
var srv: ?*server.Server = null;
var sock_buf: [105]u8 = @splat(0);
var sock_len: usize = 0;

/// Call once at launch, on the main thread. A failure to listen is logged and the app runs without
/// the socket (a second MeowTerm finds the first one's socket busy).
pub fn start() void {
    bus = events.Bus.init(gpa);
    tracker = events.Tracker.init(gpa);
    ready = true;
    notifyMod.on_click = clickTab;
    var pb: [600]u8 = undefined;
    const path = client.serverPath(&pb) orelse return u.log("ipc: no socket path", .{});
    srv = server.Server.start(gpa, path, serverHandler, null) catch |e| {
        u.log("ipc: socket not started: {s}", .{@errorName(e)});
        return;
    };
    @memcpy(sock_buf[0..path.len], path);
    sock_len = path.len;
    crashlog.setSocket(path);
    u.log("ipc: listening on {s}", .{path});
}

/// A click on one of our notifications: select the tab and pane it came from, if they still exist.
/// A closed tab only brings the window forward; a closed window does nothing.
fn clickTab(uid: u64, tab: u64, pane: u64) void {
    const w = window.byUid(uid) orelse return;
    if (w.model.tab(tab) == null) return window.bringFront(w);
    w.model.select(tab);
    if (pane != 0) w.model.setActivePane(tab, pane);
    window.changed(w);
    window.bringFront(w);
}

/// Quit: stop listening and remove the socket file, so the next start finds no stale file.
pub fn stop() void {
    if (sock_len == 0) return;
    // The accept thread and the connection threads end with the process; only the file is removed.
    var z: [106:0]u8 = @splat(0);
    @memcpy(z[0..sock_len], sock_buf[0..sock_len]);
    _ = sys.unlink(&z);
    sock_len = 0;
}

/// `MEOWTERM_SOCKET` for each shell, or null when the server is not running.
pub fn socketEnv() ?[*:0]const u8 {
    if (sock_len == 0) return null;
    return @ptrCast(&sock_buf);
}

// Events

const BusSink = struct {
    pub fn emit(_: *BusSink, line: []const u8) void {
        bus.emit(line);
    }
};
var sink = BusSink{};

/// The window's tab list changed: raises tab_created, tab_closed, tab_focused and tab_title.
pub fn track(w: *Win) void {
    if (ready) tracker.update(w.uid, &w.model, &sink);
}

pub fn windowClosed(w: *Win) void {
    if (ready) tracker.forget(w.uid, &sink);
}

pub fn bell(w: *Win, s: *Surface) void {
    if (!ready or bus.count() == 0) return;
    var o = proto.Out.init(gpa);
    defer o.deinit();
    events.bell(&o, w.uid, s.tab, s.pane) catch return;
    bus.emit(o.bytes());
}

pub fn notification(w: *Win, s: *Surface) void {
    if (!ready or bus.count() == 0) return;
    var o = proto.Out.init(gpa);
    defer o.deinit();
    events.notification(&o, w.uid, s.tab, s.pane) catch return;
    bus.emit(o.bytes());
}

pub fn commandFinished(w: *Win, s: *Surface, exit_code: i64, duration_ns: u64) void {
    if (!ready or bus.count() == 0) return;
    var o = proto.Out.init(gpa);
    defer o.deinit();
    events.commandFinished(&o, w.uid, s.tab, s.pane, exit_code, duration_ns) catch return;
    bus.emit(o.bytes());
}

// The host

const AppHost = struct {
    pub fn windows(_: *AppHost, a: std.mem.Allocator) ![]const ops.WinView {
        const key = window.current();
        const list = try a.alloc(ops.WinView, window.wins.items.len);
        for (window.wins.items, list) |w, *o| o.* = .{ .uid = w.uid, .key = key != null and key.? == w, .win = &w.model };
        return list;
    }

    fn win(uid: u64) !*Win {
        return window.byUid(uid) orelse error.NoSuchWindow;
    }

    pub fn newTab(_: *AppHost, uid: u64, o: ops.NewTab) !ws.Created {
        const w = try win(uid);
        // Appended at the end, so ten calls give ten tabs in order. The focus changes only on request.
        const made = try w.model.newTab(.{ .cwd = o.cwd orelse w.model.folder orelse runtime.defaultFolder(), .where = .end, .focus = o.focus });
        if (o.title) |t| try w.model.setUserTitle(made.tab, t);
        if (o.command) |c| {
            const dup = try gpa.dupe(u8, c);
            w.pending.put(gpa, made.pane, dup) catch {
                gpa.free(dup);
                return error.OutOfMemory;
            };
        }
        window.changed(w);
        if (o.focus) window.bringFront(w);
        return made;
    }

    pub fn focusTab(_: *AppHost, uid: u64, tab: u64) !void {
        const w = try win(uid);
        w.model.select(tab);
        window.changed(w);
        window.bringFront(w);
    }

    /// No confirmation: a script asked for it, and a dialog would stop the script.
    pub fn closeTab(_: *AppHost, uid: u64, tab: u64) !void {
        const w = try win(uid);
        const r = try w.model.closeTab(tab, true);
        if (r.window_empty) window.closeEmpty(w) else window.changed(w);
    }

    pub fn renameTab(_: *AppHost, uid: u64, tab: u64, title: []const u8) !void {
        const w = try win(uid);
        try w.model.setUserTitle(tab, title);
        window.changed(w);
    }

    pub fn sendText(_: *AppHost, uid: u64, pane: u64, text: []const u8, enter: bool) !void {
        const w = try win(uid);
        if (w.surfaces.get(pane) == null) return error.NoSuchPane;
        // A Return inside pasted text does not run the line: it has to be the key.
        agents.typeText(uid, pane, text, enter);
    }

    pub fn themes(_: *AppHost, a: std.mem.Allocator) ![]const []const u8 {
        themes_mod.loadList();
        const src = themes_mod.allNames();
        const out = try a.alloc([]const u8, src.len);
        for (src, out) |s, *d| d.* = s;
        return out;
    }

    pub fn themeCurrent(_: *AppHost) ?[]const u8 {
        return runtime.settings.theme;
    }

    /// The same effect as Save in the picker: `theme = NAME` in the MeowTerm config, then a reload.
    pub fn themeSet(_: *AppHost, name: []const u8) !void {
        var pb: [600]u8 = undefined;
        const p = paths.meowtermConfig(&pb) orelse return error.NoConfigPath;
        const old: []u8 = paths.readAll(gpa, p) orelse try gpa.alloc(u8, 0);
        defer gpa.free(old);
        const fresh = try config.setKey(gpa, old, "theme", name);
        defer gpa.free(fresh);
        if (!paths.writeAll(p, fresh)) return error.ConfigNotWritten;
        runtime.previewTheme(null);
    }

    pub fn model(_: *AppHost, uid: u64) !*ws.Window {
        return &(try win(uid)).model;
    }

    pub fn changed(_: *AppHost, uid: u64) void {
        if (window.byUid(uid)) |w| window.changed(w);
    }

    pub fn notify(_: *AppHost, uid: u64, tab: u64, title: []const u8, body: []const u8) !void {
        notifyMod.post(title, body, if (uid != 0 and tab != 0) .{ .win = uid, .tab = tab } else null);
    }

    pub fn agentStart(_: *AppHost, uid: u64, a: ops.AgentStart) !ws.Created {
        const w = try win(uid);
        const p: agents.Provider = if (std.mem.eql(u8, a.provider, "claude")) .claude else if (std.mem.eql(u8, a.provider, "codex")) .codex else .kiro;
        return agents.startInNewTab(w, p, a.cwd, a.resume_id);
    }

    pub fn agentStatus(_: *AppHost, uid: u64, pane: u64, state: ?@import("../agent/reported.zig").State, text: []const u8) !void {
        try agents.reportStatus(uid, pane, state, text);
    }

    pub fn programResume(_: *AppHost, uid: u64, pane: u64, cmd: ?[]const u8) !void {
        try agents.reportResume(uid, pane, cmd);
    }

    pub fn history(_: *AppHost, a: std.mem.Allocator) ![]const ops.HistoryRow {
        const sums = agents.historyNow(a);
        const rows = try a.alloc(ops.HistoryRow, sums.len);
        const store = agents.storePtr();
        for (sums, rows) |s, *r| r.* = .{
            .provider = @tagName(s.provider),
            .id = s.id,
            .title = historyMod.displayTitle(store, s),
            .folder = s.folder,
            .updated = s.updated,
        };
        return rows;
    }

    pub fn reload(_: *AppHost) !void {
        runtime.reload();
    }

    pub fn openFolder(_: *AppHost, path: []const u8) !ops.FolderResult {
        const z = try gpa.dupeSentinel(u8, path, 0);
        defer gpa.free(z);
        if (!sys.isDir(z)) return error.NotAFolder;
        const r = try window.openFolder(path);
        return .{ .win = r.win.uid, .tab = r.tab, .created_window = r.created };
    }
};

const themes_mod = themes;

// Hop from a connection thread to the main thread. The connection thread waits on a pipe, so no
// lock is needed and the request lives on its stack for the whole round trip.

const Job = struct { line: []const u8, out: *proto.Out, fd: c_int, wfd: c_int, result: server.Result = .reply };

fn serverHandler(_: ?*anyopaque, fd: c_int, line: []const u8, out: *proto.Out) server.Result {
    var fds: [2]c_int = undefined;
    if (sys.pipe(&fds) != 0) {
        proto.errReply(out, proto.salvageId(line), "the app could not take the request") catch {};
        return .reply;
    }
    var job = Job{ .line = line, .out = out, .fd = fd, .wfd = fds[1] };
    u.onMain(&job, runJob);
    var b: [1]u8 = undefined;
    while (true) {
        const n = sys.read(fds[0], &b, 1);
        if (n < 0 and sys.errno() == sys.EINTR) continue;
        break;
    }
    _ = sys.close(fds[0]);
    _ = sys.close(fds[1]);
    return job.result;
}

/// `meow events --type a,b`: the request's `value` field names the events wanted, copied into `buf`.
/// Null when the list is longer than `buf`.
fn filterOf(line: []const u8, buf: []u8) ?[]const u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const req = proto.parseRequest(arena.allocator(), line) catch return buf[0..0];
    const v = req.value orelse return buf[0..0];
    if (v.len > buf.len) return null;
    @memcpy(buf[0..v.len], v);
    return buf[0..v.len];
}

fn runJob(ctx: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(ctx.?));
    defer _ = sys.write(job.wfd, "x", 1);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    if (comptime u.test_mode) if (testcmd.isTest(job.line)) return testexec.handle(arena.allocator(), job.line, job.out);
    var host = AppHost{};
    const outcome = ops.handle(AppHost, &host, arena.allocator(), job.line, job.out);
    if (outcome != .subscribe) return;
    if (bus.count() >= events.max_subscribers) {
        proto.errReply(job.out, proto.salvageId(job.line), "too many event subscribers") catch {};
        return;
    }
    var fb: [64]u8 = undefined;
    const filter = filterOf(job.line, &fb) orelse {
        proto.errReply(job.out, proto.salvageId(job.line), "the event list is too long") catch {};
        return;
    };
    // The reply goes out first, then the connection joins the bus, so no event precedes it.
    job.out.raw("\n") catch return;
    if (!sys.writeAll(job.fd, job.out.bytes())) return;
    if (bus.addFiltered(job.fd, filter)) job.result = .detach;
}
