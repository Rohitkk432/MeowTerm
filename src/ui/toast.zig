//! In-app cards for agent events (round 2, 3g-A): a card at the lower right of the window when an agent in another tab
//! needs you or has finished, with a Jump button. "Needs you" stays 8 seconds, "finished" 5; three show, up to 8 wait
//! (model/toastq.zig). One view per window, added to the content view while a card shows and removed when none is left.
//! No timer: each card arms one one-shot dispatch for its own expiry. Nothing animates, so Reduce Motion needs no case.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const toastq = @import("../model/toastq.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const window = @import("window.zig");
const statusbar = @import("statusbar.zig");
const runtime = @import("../ghostty/runtime.zig");
const ws = @import("../model/workspace.zig");

const Win = window.Win;
const gpa = std.heap.c_allocator;

const card_w: f64 = 300;
const card_h: f64 = 52;
const card_gap: f64 = 8;
const more_h: f64 = 18;
const edge: f64 = 14;
const jump_w: f64 = 52;

var q = toastq.Queue{};
const View = struct { uid: u64, view: objc.Object };
var views: std.ArrayList(View) = .empty;
var view_class: ?objc.Class = null;

fn z(v: f64) f64 {
    return look.z(v);
}

/// An agent event in tab `tab` of `w`. Shown only for a tab that is not in front.
pub fn show(w: *Win, tab: ws.Id, kind: toastq.Kind) void {
    if (!runtime.settings.toasts or u.test_mode or w.dead) return;
    if (w.model.active == tab and u.app().getProperty(bool, "isActive")) return;
    const id = q.push(w.uid, tab, kind, w.model.displayTitle(tab), u.nowMs());
    place(w);
    const ctx = gpa.create(Expire) catch return;
    ctx.* = .{ .id = id };
    u.onMainAfter(@intCast(kind.holdMs() + 50), ctx, expireCb);
}

const Expire = struct { id: u64 };

fn expireCb(c: ?*anyopaque) callconv(.c) void {
    const e: *Expire = @ptrCast(@alignCast(c.?));
    defer gpa.destroy(e);
    var win: u64 = 0;
    for (q.items[0..q.len]) |it| if (it.id == e.id) {
        win = it.win;
    };
    if (!q.remove(e.id)) return;
    if (window.byUid(win)) |w| place(w);
}

fn viewOf(uid: u64) ?objc.Object {
    for (views.items) |v| if (v.uid == uid) return v.view;
    return null;
}

fn dropView(uid: u64) void {
    for (views.items, 0..) |v, i| if (v.uid == uid) {
        _ = views.swapRemove(i);
        // The removal can run inside the view's own click: keep it alive until the event is done.
        v.view.msgSend(void, "retain", .{});
        v.view.msgSend(void, "removeFromSuperview", .{});
        v.view.msgSend(void, "autorelease", .{});
        return;
    };
}

fn ensureClass() void {
    if (view_class != null) return;
    view_class = u.defineClass("NSView", "MTToast", "mt_win", .{
        .{ "isFlipped", yes },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
    }, null);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    return if (w.dead) null else w;
}

fn heightFor(n: usize, hidden: usize) f64 {
    const nf: f64 = @floatFromInt(n);
    return z(card_h) * nf + z(card_gap) * @max(0, nf - 1) + (if (hidden > 0) z(more_h) + z(card_gap) else 0);
}

/// Creates, sizes or removes the window's card view to match the queue.
pub fn place(w: *Win) void {
    if (w.dead) return;
    const n = @min(q.count(w.uid), toastq.visible);
    if (n == 0) return dropView(w.uid);
    const hidden = q.hidden(w.uid);
    const v = viewOf(w.uid) orelse blk: {
        ensureClass();
        const nv = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = z(card_w), .h = z(card_h) }});
        nv.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
        nv.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 32)}); // flexible left and top margins: it keeps its distance from the right and bottom edges
        w.root.msgSend(void, "addSubview:", .{nv.value});
        nv.msgSend(void, "release", .{}); // the root keeps its own reference
        views.append(gpa, .{ .uid = w.uid, .view = nv }) catch {
            // Untracked, the next `place` would make a second card: take this one out again (the root's reference was the last).
            nv.msgSend(void, "removeFromSuperview", .{});
            return;
        };
        break :blk nv;
    };
    const b = w.root.getProperty(u.Rect, "bounds");
    const sb = statusbar.height();
    const h = heightFor(n, hidden);
    const bottom = (if (sb > 0) sb else z(look.space.panel_inset)) + z(edge);
    v.msgSend(void, "setFrame:", .{u.Rect{ .x = b.w - z(card_w) - z(edge) - z(look.space.panel_inset), .y = bottom, .w = z(card_w), .h = h }});
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    var buf: [toastq.visible]toastq.Item = undefined;
    const items = q.shown(w.uid, &buf);
    const p = window.palette;
    const fill = theme.Color.rgb(0x0a, 0x0c, 0x0f);
    const white = theme.Color.rgb(0xff, 0xff, 0xff);
    const fs = z(look.font.body);
    for (items, 0..) |it, i| {
        const y = @as(f64, @floatFromInt(i)) * (z(card_h) + z(card_gap));
        const r = u.Rect{ .x = 0, .y = y, .w = z(card_w), .h = z(card_h) };
        draw.fillRound(r, z(look.popup.cardR()), fill, 0.97);
        draw.strokeRound(r, z(look.popup.cardR()), white, look.popup.whiteEdge(0.12), look.stroke.hairline);
        const tint = if (it.kind == .needs_you) p.warning else p.success;
        draw.fillDot(r.x + z(16), y + z(card_h) / 2, z(8), tint);
        const tx = r.x + z(30);
        const tw = z(card_w) - z(30) - z(jump_w) - z(24);
        draw.textMid(it.titleText(), tx, y + z(19), tw, fs, white, .rounded_semibold);
        draw.textMid(if (it.kind == .needs_you) "needs you" else "finished", tx, y + z(36), tw, z(look.font.label), tint, .regular);
        const jr = jumpRect(y);
        draw.fillRound(jr, z(if (look.popup.flat) look.popup.ctlR() else 6), white, 0.14);
        draw.textMid("Jump", jr.x + z(10), jr.y + jr.h / 2, jr.w - z(12), z(look.font.label), white, .regular);
    }
    const hidden = q.hidden(w.uid);
    if (hidden > 0) {
        var mb: [32]u8 = undefined;
        const t = std.fmt.bufPrint(&mb, "+{d} more", .{hidden}) catch return;
        const y = @as(f64, @floatFromInt(items.len)) * (z(card_h) + z(card_gap));
        draw.textMid(t, z(8), y + z(more_h) / 2, z(card_w), z(look.font.caption), p.secondary, .regular);
    }
}

fn jumpRect(y: f64) u.Rect {
    return .{ .x = z(card_w) - z(jump_w) - z(12), .y = y + (z(card_h) - z(26)) / 2, .w = z(jump_w), .h = z(26) };
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const v = u.obj(self);
    const pt = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    var buf: [toastq.visible]toastq.Item = undefined;
    const items = q.shown(w.uid, &buf);
    for (items, 0..) |it, i| {
        const y = @as(f64, @floatFromInt(i)) * (z(card_h) + z(card_gap));
        if (pt.y < y or pt.y > y + z(card_h)) continue;
        const jr = jumpRect(y);
        const on_jump = pt.x >= jr.x and pt.x <= jr.x + jr.w;
        const tab = it.tab;
        _ = q.remove(it.id);
        place(w);
        if (on_jump and w.model.tab(tab) != null) {
            w.model.select(tab);
            window.changed(w);
        }
        return;
    }
}

/// A window is closing: its cards go with it (the view is freed with the window's content view).
pub fn windowClosed(w: *Win) void {
    for (views.items, 0..) |v, i| if (v.uid == w.uid) {
        _ = views.swapRemove(i);
        break;
    };
    var i: usize = 0;
    while (i < q.len) {
        if (q.items[i].win == w.uid) _ = q.remove(q.items[i].id) else i += 1;
    }
}
