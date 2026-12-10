//! The bottom status bar (UI build 2c-B): one thin row across the window under the panels. At the left the folder of the
//! active tab, then "N agents working" with a teal dot; at the right an amber "N needs you" block. A click opens the agents
//! inbox. It replaces the count chip of the title row while the Settings option "Status bar" is on. It has no timer: it is
//! redrawn with the title row, which already redraws when an agent's state or the active tab changes.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const agentsinbox = @import("agentsinbox.zig");
const agents = @import("../agent/manager.zig");
const groups = @import("../model/agentgroups.zig");
const program = @import("../agent/program.zig");
const fsutil = @import("../agent/fsutil.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const notch = @import("notch.zig");
const sidebar = @import("sidebar.zig");
const keymode = @import("keymode.zig");
const gitwatch = @import("../agent/gitwatch.zig");
const ports_agent = @import("../agent/ports.zig");
const ports_mod = @import("../model/ports.zig");
const seg_mod = @import("../model/statusseg.zig");
const battery_mod = @import("../app/sysbattery.zig");
const sysmon = @import("../app/sysmon.zig");
const sysrate = @import("../app/sysrate.zig");

const Win = window.Win;
const z = look.z;
const S = look.status_bar;

var view_class: ?objc.Class = null;

/// The row's height: 0 while the option is off.
pub fn height() f64 {
    return if (runtime.settings.status_bar) z(if (runtime.settings.calm_status_bar) S.calm_h else S.h) else 0;
}

/// A hidden view the root owns (the creator's reference is dropped after `addSubview:`).
pub fn create(w: *Win) objc.Object {
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTStatusBar", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = z(S.h) }});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    // The badge's hover card: mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect. The view keeps the area.
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    view.msgSend(void, "setHidden:", .{true});
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2)}); // grows with the window's width, stays at the bottom
    return view;
}

pub fn redraw(w: *Win) void {
    if (!runtime.settings.status_bar) return;
    w.status_view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    return if (w.dead) null else w;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// What the bar draws, in order: the folder, the working count, the mode (resize), the branch, the ports; from the right
/// edge: "N needs you", the clock, the battery, the usage of the active agent. Round 2 adds the segments after the
/// first three; the ports are the only part that takes a click (they open http://localhost:PORT).
const PortHit = struct { rect: u.Rect, port: u16 };
/// One hit list per window (a few windows are kept, the oldest slot is reused), so a click in window A still finds its
/// ports after window B drew.
const HitSet = struct { win: u64 = 0, n: usize = 0, hits: [ports_mod.max]PortHit = undefined, badge: ?u.Rect = null, badge_hot: bool = false };
var hit_sets: [4]HitSet = @splat(.{});
var hit_next: usize = 0;

/// The set of window `win` without taking a slot: pointer events must not evict another window's set.
fn findSet(win: u64) ?*HitSet {
    for (&hit_sets) |*h| if (h.win == win) return h;
    return null;
}

fn hitSetFor(win: u64) *HitSet {
    for (&hit_sets) |*h| if (h.win == win) return h;
    const h = &hit_sets[hit_next];
    hit_next = (hit_next + 1) % hit_sets.len;
    h.* = .{ .win = win };
    return h;
}

/// The pointer is over the CPU and memory badge of window `win` (the sidebar refreshes the open card then).
pub fn badgeHot(win: u64) bool {
    for (&hit_sets) |*h| if (h.win == win) return h.badge_hot;
    return false;
}

/// The last minute the clock and battery were read; the manager's one-second poll calls `tick`.
var last_minute: i64 = -1;
var battery_cache: ?battery_mod.Level = null;

/// From the poll that already runs every second: redraws the bar when the minute changes while a clock or battery shows.
pub fn tick() void {
    const cfg = &runtime.settings;
    if (!cfg.status_bar or !(cfg.status_time or cfg.status_battery)) return;
    const minute = @divTrunc(fsutil.now(), 60);
    if (minute == last_minute) return;
    last_minute = minute;
    if (cfg.status_battery) battery_cache = battery_mod.read();
    for (window.wins.items) |w| if (!w.dead) redraw(w);
}

fn secsOfDay() u32 {
    var t: i64 = fsutil.now();
    var tm: Tm = undefined;
    if (localtime_r(&t, &tm) == null) return 0;
    return @intCast(@as(i64, tm.hour) * 3600 + @as(i64, tm.min) * 60 + tm.sec);
}

const Tm = extern struct { sec: c_int, min: c_int, hour: c_int, mday: c_int, mon: c_int, year: c_int, wday: c_int, yday: c_int, isdst: c_int, gmtoff: c_long, zone: ?[*:0]const u8 };
extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

/// Draws `text` in `color` from `x`, at most `room` wide, and returns where the next segment starts.
fn seg(text: []const u8, x: f64, cy: f64, room: f64, fs: f64, color: theme.Color) f64 {
    if (text.len == 0 or room < z(24)) return x;
    const tw = @min(draw.textWidth(text, fs, .regular) + 2, room);
    draw.textMid(text, x, cy, tw, fs, color, .regular);
    return x + tw + z(S.gap) * 2;
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const cfg = &runtime.settings;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.backdrop, 1);
    const cy = @floor(b.h / 2);
    const fs = z(look.font.label);
    const hs = hitSetFor(w.uid);
    hs.n = 0;
    var x = z(S.pad);
    // The folder of the active tab, short and grey.
    const cwd = w.model.activeCwd(w.model.active);
    if (cwd) |d| {
        var pb: [64]u8 = undefined;
        const short = program.shortPath(&pb, d, fsutil.home());
        const tw = @min(draw.textWidth(short, fs, .regular) + 2, b.w * 0.3);
        draw.textMid(short, x, cy, tw, fs, pal.tertiary, .regular);
        x += tw + z(S.gap) * 2;
    }
    const c = agents.census();
    var wb: [32]u8 = undefined;
    const working = groups.workingText(&wb, c.working);
    var right = b.w - z(S.pad);
    var nb: [32]u8 = undefined;
    const needs = groups.needsText(&nb, c.needs_you);
    if (needs.len > 0) {
        const bw = draw.pillWidth(needs, fs, z(S.block_pad));
        const r = u.Rect{ .x = right - bw, .y = cy - z(S.block_h) / 2, .w = bw, .h = z(S.block_h) };
        draw.pill(r, needs, fs, pal.warning, look.alpha.needs_pill * 2, pal.warning);
        right = r.x - z(S.gap);
    }
    // B1: "CPU 11% \u{b7} 12.2G", short, from the sidebar's own two second sample (no timer here). Hovering it opens the
    // System usage card, which the sidebar's footer pill no longer does while this bar is on.
    hs.badge = null;
    if (cfg.calm_status_bar) {
        const rd = sysmon.latest();
        var lb: [40]u8 = undefined;
        const t = sysrate.badgeText(&lb, rd.cpu, rd.mem_used);
        const tw = draw.textWidth(t, fs, .regular) + 2;
        if (t.len > 0 and right - tw > x + z(60)) {
            draw.textMid(t, right - tw, cy, tw, fs, pal.secondary, .regular);
            hs.badge = .{ .x = right - tw - z(4), .y = 0, .w = tw + z(8), .h = b.h };
            right -= tw + z(S.gap) * 2;
        }
    }
    // The badge went (narrow bar, setting off) while its card was open: close the card now, not at the next move.
    if (hs.badge == null and hs.badge_hot) leave(w, hs);
    // Right to left: clock, battery, usage (3q-B).
    if (cfg.status_time) {
        var tb: [8]u8 = undefined;
        const t = seg_mod.clock(&tb, secsOfDay());
        const tw = draw.textWidth(t, fs, .regular) + 2;
        if (right - tw > x + z(60)) {
            draw.textMid(t, right - tw, cy, tw, fs, pal.secondary, .regular);
            right -= tw + z(S.gap) * 2;
        }
    }
    if (cfg.status_battery) {
        if (battery_cache) |lv| {
            var bb: [16]u8 = undefined;
            const t = seg_mod.battery(&bb, lv.percent, lv.charging);
            const tw = draw.textWidth(t, fs, .regular) + 2;
            if (right - tw > x + z(60)) {
                draw.textMid(t, right - tw, cy, tw, fs, if (lv.percent <= 15 and !lv.charging) pal.warning else pal.secondary, .regular);
                right -= tw + z(S.gap) * 2;
            }
        }
    }
    if (cfg.status_usage) if (agents.entryOfTab(w, w.model.active)) |e| {
        var ub: [64]u8 = undefined;
        var lb: [96]u8 = undefined;
        const base = notch.inlineText(&ub, agents.slotOfEntry(e));
        const t = if (agents.accountLabelOf(e)) |nm| (std.fmt.bufPrint(&lb, "{s} \u{b7} {s}", .{ nm, base }) catch base) else base;
        const tw = @min(draw.textWidth(t, fs, .regular) + 2, z(190));
        if (right - tw > x + z(60)) {
            draw.textMid(t, right - tw, cy, tw, fs, pal.secondary, .regular);
            right -= tw + z(S.gap) * 2;
        }
    };
    // Left to right: working count, mode, branch, ports.
    if (working.len > 0 and x + z(S.dot) + z(S.gap) < right) {
        draw.fillDot(x + z(S.dot) / 2, cy, z(S.dot), pal.accent);
        const tw = @min(draw.textWidth(working, fs, .regular) + 2, @max(0, right - x - z(S.dot) - z(S.gap)));
        draw.textMid(working, x + z(S.dot) + z(S.gap), cy, tw, fs, pal.secondary, .regular);
        x += z(S.dot) + z(S.gap) + tw + z(S.gap) * 2;
    }
    if (keymode.label(w)) |m| {
        const bw = @min(draw.pillWidth(m, fs, z(S.block_pad)), @max(0, right - x));
        if (bw > z(40)) {
            const r = u.Rect{ .x = x, .y = cy - z(S.block_h) / 2, .w = bw, .h = z(S.block_h) };
            draw.pill(r, m, fs, pal.accent, look.alpha.needs_pill * 2, pal.accent);
            x += bw + z(S.gap);
        }
    }
    if (cfg.status_branch) if (cwd) |d| {
        gitwatch.touch(d, false);
        if (gitwatch.on_change == null) gitwatch.on_change = sidebar.onGitChange;
        if (gitwatch.lookup(d)) |g| {
            var bb: [64]u8 = undefined;
            x = seg(seg_mod.branch(&bb, g.branch, g.ahead, g.behind), x, cy, right - x, fs, pal.secondary);
        }
    };
    if (cfg.status_ports) for (ports_agent.of(w.uid, w.model.active)) |p| {
        var pb: [12]u8 = undefined;
        const t = std.fmt.bufPrint(&pb, ":{d}", .{p.port}) catch continue;
        const tw = draw.textWidth(t, fs, .regular) + 2;
        if (x + tw > right or hs.n == hs.hits.len) break;
        draw.textMid(t, x, cy, tw, fs, pal.accent, .regular);
        hs.hits[hs.n] = .{ .rect = .{ .x = x - z(3), .y = 0, .w = tw + z(6), .h = b.h }, .port = p.port };
        hs.n += 1;
        x += tw + z(S.gap);
    };
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const v = u.obj(self);
    const pt = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const hs = findSet(w.uid) orelse return;
    const r = hs.badge orelse return leave(w, hs);
    const inside = pt.x >= r.x and pt.x <= r.x + r.w and pt.y >= r.y and pt.y <= r.y + r.h;
    if (inside and !hs.badge_hot) {
        hs.badge_hot = true;
        sidebar.monCardHover(w, v, r, true);
    } else if (inside) sidebar.monCardKeep(w) else leave(w, hs);
}

fn leave(w: *Win, hs: *HitSet) void {
    if (!hs.badge_hot) return;
    hs.badge_hot = false;
    sidebar.monCardHover(w, w.status_view, .{ .x = 0, .y = 0, .w = 0, .h = 0 }, false);
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (findSet(w.uid)) |hs| leave(w, hs);
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const v = u.obj(self);
    const pt = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const hs = hitSetFor(w.uid);
    for (hs.hits[0..hs.n]) |h| {
        if (pt.x < h.rect.x or pt.x > h.rect.x + h.rect.w) continue;
        var ub: [48]u8 = undefined;
        const url = std.fmt.bufPrintSentinel(&ub, "http://localhost:{d}", .{h.port}, 0) catch return;
        const nsurl = u.cls("NSURL").msgSend(u.objc.Object, "URLWithString:", .{u.str(url).value});
        _ = u.cls("NSWorkspace").msgSend(u.objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{nsurl.value});
        return;
    }
    agentsinbox.toggle(w);
}
