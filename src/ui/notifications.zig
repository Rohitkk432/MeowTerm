//! The notifications centre: the bell in the title row and the popover under it. It lists the last 50 events newest first
//! (a finished agent, an agent that needs you, a terminal notification), a point marks the ones not seen, and a click
//! selects the tab the event came from. The list is in memory only (model/inbox.zig); the Settings switch "Keep history"
//! turns it off.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const inbox = @import("../model/inbox.zig");
const fsutil = @import("../agent/fsutil.zig");
const runtime = @import("../ghostty/runtime.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const ov = @import("overlay_layout.zig");
const geometry = @import("geometry.zig");
const theme = @import("theme.zig");
const titlerow = @import("titlerow.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const N = look.notifications;

var log = inbox.Log{};

/// Tabs whose notifications are muted (round 2, 3h-A). In memory only.
var muted = @import("../model/mute.zig").Set{};

/// The latest finished command of each tab you were not looking at (round 2, 3s-A).
pub var chips = @import("../model/cmdchip.zig").Store{};

pub fn isMuted(w: *Win, tab: ws.Id) bool {
    return muted.has(w.uid, tab);
}

/// Mutes or unmutes a tab; returns the new state. The row redraws to show or hide its bell with a slash.
pub fn toggleMute(w: *Win, tab: ws.Id) bool {
    const now = muted.toggle(w.uid, tab);
    @import("sidebar.zig").redraw(w);
    return now;
}

/// Drops every mute of a window that is closing, so closed windows do not fill the 64-entry set.
pub fn windowClosed(w: *Win) void {
    var i: usize = 0;
    while (i < muted.len) {
        if (muted.wins[i] == w.uid) muted.forget(muted.wins[i], muted.tabs[i]) else i += 1;
    }
}

/// Drops the mutes of tabs that are gone. Called after every model change: at most 64 entries, no I/O.
pub fn pruneMuted(w: *Win) void {
    var i: usize = 0;
    while (i < muted.len) {
        if (muted.wins[i] == w.uid and w.model.tab(muted.tabs[i]) == null) {
            muted.forget(muted.wins[i], muted.tabs[i]);
        } else i += 1;
    }
}

const Ui = struct {
    uid: u64,
    content: objc.Object,
    sel: ?usize = null,
    scroll: usize = 0,
};

var ui: ?*Ui = null;
var view_class: ?objc.Class = null;

fn z(v: f64) f64 {
    return look.z(v);
}

/// Events nobody has looked at, for the point on the bell.
pub fn unseen() usize {
    return log.unseen();
}

/// An event happened in tab `tab` of `w`. Nothing is kept while the setting is off.
pub fn record(kind: inbox.Kind, w: *Win, tab: ws.Id, detail: []const u8) void {
    if (!runtime.settings.notify_history) return;
    log.push(kind, w.uid, tab, w.model.displayTitle(tab), detail, fsutil.now());
    refreshAll();
}

/// A notice a terminal sent: its own title and body.
pub fn recordNotice(w: ?*Win, tab: ws.Id, title: []const u8, body: []const u8) void {
    if (!runtime.settings.notify_history) return;
    log.push(.notice, if (w) |x| x.uid else 0, tab, if (title.len > 0) title else "Terminal", body, fsutil.now());
    refreshAll();
}

fn refreshAll() void {
    for (window.wins.items) |w| if (!w.dead) titlerow.redraw(w);
    if (ui) |s| {
        log.markSeen();
        resize(s);
        s.content.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

pub fn isOpen(w: *Win) bool {
    const s = ui orelse return false;
    return s.uid == w.uid and overlay.popoverOpen(w.ns);
}

pub fn toggle(w: *Win) void {
    if (isOpen(w)) return overlay.closePopover(w.ns);
    open(w);
}

fn ensureClass() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTNotifications", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn stateOf(self: u.Id) ?*Ui {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn visibleRows() usize {
    return @min(log.len, N.max_rows);
}

fn height() f64 {
    if (log.len == 0) return z(N.header_h + N.empty_h);
    return z(N.header_h) + z(N.row_h) * @as(f64, @floatFromInt(visibleRows())) + z(look.space.sm);
}

fn open(w: *Win) void {
    ensureClass();
    const h = overlay.hostFor(w.ns) orelse return;
    overlay.closePopover(w.ns);
    // A list open in another window closes first; its close callback frees its state.
    if (ui) |old| if (window.byUid(old.uid)) |ow| overlay.closePopover(ow.ns);
    const s = gpa.create(Ui) catch return;
    const hb = overlay.hostBounds(h);
    const pw = @min(z(N.width), hb.w - 2 * z(look.space.md));
    s.* = .{ .uid = w.uid, .content = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = pw, .h = height() }}) };
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(s))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), s.content.value, @as(?*anyopaque, null) });
    s.content.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    ui = s;
    // Right edges line up with the bell, under the row.
    const bell = u.Rect{ .x = geometry.titleButtonX(hb.w, .bell), .y = 0, .w = geometry.titleButtonW(.bell), .h = geometry.titleRowH() };
    const r = ov.popoverRect(.{ .x = bell.x, .y = bell.y, .w = bell.w, .h = bell.h }, pw, height(), hb, true);
    if (!overlay.showPopover(w.ns, s.content, r, false, s, closedCb)) {
        ui = null;
        s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        s.content.msgSend(void, "release", .{}); // never added to a panel: ours was the only reference
        gpa.destroy(s);
        return;
    }
    // The events listed now count as seen once the list is on screen; the point on the bell goes.
    log.markSeen();
    titlerow.redraw(w);
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.content.value});
}

fn closedCb(ctx: ?*anyopaque) void {
    // The state this popover was opened with, not the global: it frees exactly that state, once.
    const s: *Ui = @ptrCast(@alignCast(ctx orelse return));
    if (ui == s) ui = null;
    s.content.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    // Ends the +1 of `alloc` in open(); the panel still holds the view during this callback.
    s.content.msgSend(void, "release", .{});
    gpa.destroy(s);
}

/// The list grew or was cleared while the popover is open: the popover's frame follows.
fn resize(s: *Ui) void {
    const sup = s.content.getProperty(u.Id, "superview");
    if (sup == null) return;
    const f = u.obj(sup).getProperty(u.Rect, "frame");
    const h = height();
    if (f.h == h) return;
    u.obj(sup).msgSend(void, "setFrame:", .{u.Rect{ .x = f.x, .y = f.y, .w = f.w, .h = h }});
    s.content.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = f.w, .h = h }});
}

/// "Clear" in the header: the button's rectangle.
fn clearRect(b: u.Rect) u.Rect {
    const w = draw.textWidth("Clear", z(look.font.label), .regular) + 2 * z(look.space.md);
    return .{ .x = b.w - w - z(look.space.md), .y = (z(N.header_h) - z(N.clear_h)) / 2, .w = w, .h = z(N.clear_h) };
}

fn rowAt(s: *const Ui, y: f64) ?usize {
    const top = z(N.header_h);
    if (y < top) return null;
    const i = s.scroll + @as(usize, @intFromFloat((y - top) / z(N.row_h)));
    return if (i < log.len and i < s.scroll + visibleRows()) i else null;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = pointOf(self, ev);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (log.len > 0 and p.y < z(N.header_h)) {
        const c = clearRect(b);
        if (p.x >= c.x and p.x < c.x + c.w) {
            log.clear();
            refreshAll();
        }
        return;
    }
    if (rowAt(s, p.y)) |i| choose(s, i);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const i = rowAt(s, pointOf(self, ev).y);
    if (i != s.sel) {
        s.sel = i;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    s.sel = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    if (log.len <= N.max_rows) return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY");
    if (d > 0 and s.scroll > 0) s.scroll -= 1;
    if (d < 0 and s.scroll + N.max_rows < log.len) s.scroll += 1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// Up and Down move the highlight, Return opens the row, Escape closes the list.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const n = log.len;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        125 => if (n > 0) {
            s.sel = if (s.sel) |i| @min(i + 1, n - 1) else 0;
        },
        126 => if (n > 0) {
            s.sel = if (s.sel) |i| (if (i > 0) i - 1 else 0) else 0;
        },
        36, 76 => if (s.sel) |i| return choose(s, i),
        53 => return overlay.closePopover(w.ns),
        else => {},
    }
    if (s.sel) |i| {
        if (i < s.scroll) s.scroll = i;
        if (i >= s.scroll + N.max_rows) s.scroll = i + 1 - N.max_rows;
    }
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The tab the event came from, if it still exists; its window comes to the front.
fn choose(s: *Ui, i: usize) void {
    const e = log.get(i) orelse return;
    const win_uid = e.win;
    const tab = e.tab;
    const w = window.byUid(s.uid) orelse return;
    overlay.closePopover(w.ns);
    const target = window.byUid(win_uid) orelse return;
    if (target.model.tab(tab) == null) return window.bringFront(target);
    target.model.select(tab);
    window.changed(target);
    window.bringFront(target);
}

fn kindColor(k: inbox.Kind, p: theme.Palette) theme.Color {
    return switch (k) {
        .needs_approval => p.warning,
        .finished => p.success,
        .notice => p.accent,
    };
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const pad = z(look.space.xl);
    draw.textMid("Notifications", pad, z(N.header_h) / 2, b.w - 2 * pad, z(look.font.body), p.text, .rounded_semibold);
    if (log.len > 0) {
        const c = clearRect(b);
        draw.textMid("Clear", c.x + z(look.space.md), c.y + c.h / 2, c.w, z(look.font.label), p.secondary, .regular);
    }
    draw.fillRect(.{ .x = 0, .y = z(N.header_h) - 1, .w = b.w, .h = 1 }, p.text, look.alpha.border);
    if (log.len == 0) {
        // Both lines centred under each other; the second wraps instead of being cut.
        const top = z(N.header_h) + z(look.space.xxxxl) - z(look.space.md);
        draw.textWrappedCentered("Nothing yet", .{ .x = pad, .y = top, .w = b.w - 2 * pad, .h = z(22) }, z(look.font.body), p.secondary, .regular);
        draw.textWrappedCentered("A finished agent or one that needs you appears here.", .{ .x = pad, .y = top + z(24), .w = b.w - 2 * pad, .h = z(40) }, z(look.font.label), p.tertiary, .regular);
        return;
    }
    const now = fsutil.now();
    const inset = z(look.space.sm);
    var k: usize = 0;
    while (k < visibleRows()) : (k += 1) {
        const i = s.scroll + k;
        const e = log.get(i) orelse break;
        const y = z(N.header_h) + @as(f64, @floatFromInt(k)) * z(N.row_h);
        const rect = u.Rect{ .x = inset, .y = y, .w = b.w - 2 * inset, .h = z(N.row_h) };
        if (s.sel != null and s.sel.? == i) draw.fillRound(rect, z(look.radius.chip), p.surface_hover, 1);
        const dot_x = rect.x + z(look.space.xl);
        // A point in the kind's colour; unseen events carry a ring around it.
        draw.fillDot(dot_x, y + z(N.line1_y), z(N.dot), kindColor(e.kind, p));
        const x = dot_x + z(look.space.xl);
        const room = rect.x + rect.w - x - z(look.space.md);
        const verb = inbox.verb(e.kind);
        const tw = @min(draw.textWidth(e.titleText(), z(look.font.body), .rounded), room);
        draw.textMid(e.titleText(), x, y + z(N.line1_y), room, z(look.font.body), p.text, .rounded);
        if (verb.len > 0 and room - tw > z(40)) draw.textMid(verb, x + tw + z(look.space.md), y + z(N.line1_y), room - tw - z(look.space.md), z(look.font.label), kindColor(e.kind, p), .regular);
        var ab: [16]u8 = undefined;
        var line: [200]u8 = undefined;
        const ago = inbox.agoText(&ab, now, e.at);
        const text = if (e.detailText().len > 0) (std.fmt.bufPrint(&line, "{s} \u{b7} {s}", .{ e.detailText(), ago }) catch ago) else ago;
        draw.textMid(text, x, y + z(N.line2_y), room, z(look.font.label), p.tertiary, .regular);
    }
}
