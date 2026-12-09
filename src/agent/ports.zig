//! Listening ports of the active tab (round 2, 3a-B). One `lsof` run on a worker thread, started when a tab is selected or a
//! command ends and never by a timer. The scan covers the terminal's foreground process group, so a dev server started with
//! `pnpm dev` is found and one that was sent to the background is not. shortcut: only the active tab is scanned and a server
//! that starts after the last scan shows on the next tab switch or finished command; upgrade with a libproc listener scan.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const ports = @import("../model/ports.zig");
const fsutil = @import("fsutil.zig");
const runtime = @import("../ghostty/runtime.zig");
const window = @import("../ui/window.zig");
const statusbar = @import("../ui/statusbar.zig");

const gpa = std.heap.c_allocator;

pub const Now = struct {
    win: u64 = 0,
    tab: u64 = 0,
    list: [ports.max]ports.Port = undefined,
    n: usize = 0,
};

pub var cur = Now{};
var busy = false;
/// A scan was asked for while another ran: the window to scan when it ends (0: none).
var pending_win: u64 = 0;
var last_win: u64 = 0;
var last_tab: u64 = 0;

const Job = struct { win: u64, tab: u64, pgid: i64 };
const Done = struct { win: u64, tab: u64, list: [ports.max]ports.Port, n: usize };

/// The ports found for `tab` of window `win`, or none.
pub fn of(win: u64, tab: u64) []const ports.Port {
    if (cur.win != win or cur.tab != tab) return &.{};
    return cur.list[0..cur.n];
}

var seen_pane: u64 = 0;
var seen_fg: i64 = 0;

/// From the poll that already reads each pane's foreground process every second: when the active pane's foreground process
/// changes (a dev server started, or ended), one scan follows two seconds later, after the server had time to listen.
/// This is an event, not a timer: nothing is scheduled while the process stays the same.
pub fn noteForeground(w: *window.Win, pane: u64, fg: i64) void {
    if (!runtime.settings.status_ports or fg <= 0) return;
    if (w.activePane() != pane) return;
    if (seen_pane == pane and seen_fg == fg) return;
    seen_pane = pane;
    seen_fg = fg;
    u.onMainAfter(2000, @ptrFromInt(w.uid), delayed);
}

fn delayed(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    refresh(w);
}

/// Called after a model change: scans when the active tab differs from the one scanned last.
pub fn maybeRefresh(w: *window.Win) void {
    if (!runtime.settings.status_ports) return;
    if (last_win == w.uid and last_tab == w.model.active) return;
    refresh(w);
}

/// Scans the active tab now (a command ended there, or the tab was selected).
pub fn refresh(w: *window.Win) void {
    if (!runtime.settings.status_ports or u.test_mode or w.dead) return;
    if (busy) {
        pending_win = w.uid;
        return;
    }
    last_win = w.uid;
    last_tab = w.model.active;
    const pane = w.activePane() orelse return;
    const s = w.surfaces.get(pane) orelse return;
    const pgid = s.foregroundPid();
    if (pgid <= 0) return setNone(w.uid, w.model.active);
    const j = gpa.create(Job) catch return;
    j.* = .{ .win = w.uid, .tab = w.model.active, .pgid = pgid };
    busy = true;
    const t = std.Thread.spawn(.{}, worker, .{j}) catch {
        gpa.destroy(j);
        busy = false;
        return;
    };
    t.detach();
}

fn setNone(win: u64, tab: u64) void {
    if (cur.win == win and cur.tab == tab and cur.n == 0) return;
    cur = .{ .win = win, .tab = tab };
    if (window.byUid(win)) |w| statusbar.redraw(w);
}

fn worker(j: *Job) void {
    defer gpa.destroy(j);
    const d = gpa.create(Done) catch return u.onMain(null, failed);
    d.* = .{ .win = j.win, .tab = j.tab, .list = undefined, .n = 0 };
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var cb: [160]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&cb, "/usr/sbin/lsof -nP -iTCP -sTCP:LISTEN -a -g {d} -Fcn 2>/dev/null", .{j.pgid}, 0)) |cmd| {
        if (fsutil.runShell(arena.allocator(), cmd, 64 * 1024)) |out| {
            var tmp: [ports.max]ports.Port = undefined;
            const found = ports.parse(out, &tmp);
            @memcpy(d.list[0..found.len], found);
            d.n = found.len;
        }
    } else |_| {}
    u.onMain(d, delivered);
}

fn failed(_: ?*anyopaque) callconv(.c) void {
    busy = false;
    runPending();
}

fn runPending() void {
    const id = pending_win;
    pending_win = 0;
    if (id != 0) if (window.byUid(id)) |w| refresh(w);
}

fn delivered(ctx: ?*anyopaque) callconv(.c) void {
    const d: *Done = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(d);
    busy = false;
    const changed = cur.win != d.win or cur.tab != d.tab or cur.n != d.n or !std.mem.eql(u16, &portsOf(&cur), &portsOf(d));
    cur = .{ .win = d.win, .tab = d.tab, .list = d.list, .n = d.n };
    if (changed) if (window.byUid(d.win)) |w| statusbar.redraw(w);
    runPending();
}

fn portsOf(x: anytype) [ports.max]u16 {
    var out: [ports.max]u16 = @splat(0);
    for (0..x.n) |i| out[i] = x.list[i].port;
    return out;
}
