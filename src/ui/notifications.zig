//! The notifications centre: the popover under the More button of the title row. It lists the last 50 events newest first
//! (a finished agent, an agent that needs you, a terminal notification), a point on the button says that some were not seen, and a click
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
const poprow = @import("poprow.zig");
const sidebar = @import("sidebar.zig");
const a11y = @import("a11y.zig");
const titlerow = @import("titlerow.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const N = look.notifications;
const P = look.pop;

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
    sidebar.redraw(w);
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
    /// The keyboard is on the Clear button (Tab moves between it and the list).
    on_clear: bool = false,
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
        .{ "scrollWheel:", scrollWheel },
        .{ "keyDown:", keyDown },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("notice:", axPress);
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
    return z(N.header_h) + z(P.row_h) * @as(f64, @floatFromInt(visibleRows())) + z(P.foot);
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
    const anchor = poprow.titleAnchor(hb.w, .bell);
    const r = poprow.under(anchor, pw, height(), hb);
    if (log.len > 0) s.sel = 0;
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
    overlay.setOpener(w.ns, anchor);
    _ = w.ns.msgSend(bool, "makeFirstResponder:", .{s.content.value});
    say(s, true);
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
    const w = draw.textWidth("Clear", z(look.font.label), .regular) + 2 * z(8);
    return .{ .x = b.w - w - z(P.row_pad), .y = (z(N.header_h) - z(N.clear_h)) / 2, .w = w, .h = z(N.clear_h) };
}

fn clearAll(s: *Ui) void {
    log.clear();
    s.sel = null;
    s.scroll = 0;
    s.on_clear = false;
    refreshAll();
    say(s, false);
}

fn rowAt(s: *const Ui, y: f64) ?usize {
    const top = z(N.header_h);
    if (y < top) return null;
    const i = s.scroll + @as(usize, @intFromFloat((y - top) / z(P.row_h)));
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
            clearAll(s);
        }
        return;
    }
    if (rowAt(s, p.y)) |i| choose(s, i);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const i = rowAt(s, pointOf(self, ev).y);
    // Off the rows the highlight stays, so Return always has a row.
    if (i != null and i != s.sel) {
        s.sel = i;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    if (log.len <= N.max_rows) return;
    const d = u.obj(ev).getProperty(f64, "scrollingDeltaY");
    if (d > 0 and s.scroll > 0) s.scroll -= 1;
    if (d < 0 and s.scroll + N.max_rows < log.len) s.scroll += 1;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// Up and Down move the highlight, Return opens the row, Tab goes to Clear and back, Escape closes the list.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const w = window.byUid(s.uid) orelse return;
    const n = log.len;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        125 => step(s, 1),
        126 => step(s, -1),
        48 => {
            s.on_clear = !s.on_clear and n > 0;
            if (s.on_clear) a11y.announce(w.ns, "Clear", true) else say(s, false);
        },
        36, 76, 49 => if (s.on_clear) return clearAll(s) else if (s.sel) |i| return choose(s, i),
        53 => return overlay.closePopover(w.ns),
        else => {},
    }
    s.content.msgSend(void, "setNeedsDisplay:", .{true});
}

fn step(s: *Ui, d: i64) void {
    if (log.len == 0) return;
    const i: usize = @intCast(std.math.clamp(@as(i64, if (s.sel) |x| @intCast(x) else -1) + d, 0, @as(i64, @intCast(log.len)) - 1));
    s.sel = i;
    s.on_clear = false;
    if (i < s.scroll) s.scroll = i;
    if (i >= s.scroll + N.max_rows) s.scroll = i + 1 - N.max_rows;
    say(s, false);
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

/// "Finished \u{b7} Claude \u{b7} api"; a terminal's own notice has only its text.
fn small(buf: []u8, e: *const inbox.Event) []const u8 {
    const v = inbox.verb(e.kind);
    const d = e.detailText();
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ v, if (v.len > 0 and d.len > 0) " \u{b7} " else "", d }) catch d;
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const s = stateOf(self) orelse return;
    const p = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const pad = z(P.list_pad + P.row_pad);
    const mid = z(N.header_h) / 2;
    draw.textMid("Notifications", pad, mid, b.w - 2 * pad, z(look.font.body), p.text, .semibold);
    if (log.len == 0) {
        draw.textWrappedCentered(empty_text, .{ .x = pad, .y = z(N.header_h) + z(look.space.xxl), .w = b.w - 2 * pad, .h = z(40) }, z(look.font.label), p.secondary, .regular);
        return;
    }
    const c = clearRect(b);
    draw.strokeRound(c, z(6), p.text, look.alpha.border, look.stroke.hairline);
    draw.textMid("Clear", c.x + z(8), mid, c.w, z(look.font.label), p.text, .regular);
    if (s.on_clear) draw.focusRing(c, z(6), p);
    const now = fsutil.now();
    for (0..visibleRows()) |k| {
        const i = s.scroll + k;
        const e = log.get(i) orelse break;
        var fb: sidebar.FaceBuf = .{};
        var ab: [16]u8 = undefined;
        var line: [160]u8 = undefined;
        poprow.row(.{
            .lead = lead(e, &fb),
            .title = e.titleText(),
            .small = small(&line, e),
            .end = inbox.agoText(&ab, now, e.at),
            .selected = s.sel == i and !s.on_clear,
        }, rowRect(s, i, b.w), p);
    }
}

const empty_text = "Nothing yet. An agent that finishes or needs you appears here.";

/// The tab's own tile with the state the event was about; a bell when the tab is gone.
fn lead(e: *const inbox.Event, fb: *sidebar.FaceBuf) poprow.Lead {
    const w = window.byUid(e.win) orelse return .{ .symbol = "bell" };
    var t = sidebar.faceOf(w, e.tab, fb) orelse return .{ .symbol = "bell" };
    t.word = switch (e.kind) {
        .needs_approval => .needs_you,
        .finished => .done,
        .notice => .none,
    };
    return .{ .tab = t };
}

fn rowRect(s: *const Ui, i: usize, w: f64) u.Rect {
    return .{ .x = z(P.list_pad), .y = z(N.header_h) + @as(f64, @floatFromInt(i - s.scroll)) * z(P.row_h), .w = w - 2 * z(P.list_pad), .h = z(P.row_h) };
}

// VoiceOver

fn words(buf: []u8, e: *const inbox.Event) []const u8 {
    var line: [160]u8 = undefined;
    var ab: [16]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}, {s}, {s}", .{ e.titleText(), small(&line, e), inbox.agoText(&ab, fsutil.now(), e.at) }) catch e.titleText();
}

fn say(s: *Ui, first: bool) void {
    const w = window.byUid(s.uid) orelse return;
    var b: [320]u8 = undefined;
    var o = std.Io.Writer.fixed(&b);
    if (first) o.writeAll("Notifications. ") catch {};
    var wb: [280]u8 = undefined;
    o.writeAll(if (s.sel) |i| (if (log.get(i)) |e| words(&wb, e) else "") else if (log.len == 0) empty_text else "") catch {};
    a11y.announce(w.ns, o.buffered(), !first);
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Notifications").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const s = stateOf(self) orelse return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (log.len == 0) return a11y.elements(u.obj(self), &.{.{ .role = a11y.roles.text, .label = empty_text, .rect = b }});
    var specs: [N.max_rows + 1]a11y.Spec = undefined;
    var wb: [N.max_rows][280]u8 = undefined;
    var ids: [N.max_rows][80]u8 = undefined;
    specs[0] = .{ .role = a11y.roles.button, .label = "Clear", .rect = clearRect(b), .selected = s.on_clear, .ident = "notice:clear" };
    var n: usize = 1;
    for (0..visibleRows()) |k| {
        const i = s.scroll + k;
        const e = log.get(i) orelse break;
        specs[n] = .{ .role = a11y.roles.button, .label = words(&wb[k], e), .rect = rowRect(s, i, b.w), .selected = s.sel == i, .ident = identOf(&ids[k], e) };
        n += 1;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

fn axPress(rest: []const u8) void {
    const s = ui orelse return;
    if (std.mem.eql(u8, rest, "clear")) return clearAll(s);
    var b: [80]u8 = undefined;
    var i: usize = 0;
    while (log.get(i)) |e| : (i += 1) if (std.mem.eql(u8, identOf(&b, e)["notice:".len..], rest)) return choose(s, i);
}

/// Names the event itself: rows move down when another one comes in.
fn identOf(buf: []u8, e: anytype) []const u8 {
    return std.fmt.bufPrint(buf, "notice:{d}.{d}.{d}.{s}", .{ e.win, e.tab, e.at, @tagName(e.kind) }) catch "notice:";
}
