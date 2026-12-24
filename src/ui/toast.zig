//! In-app cards for agent events: under the title row at the right when an agent in another tab needs you or has finished.
//! "Needs you" stays until the agent has its answer or the card is dismissed, "finished" 5 seconds, and longer while the
//! pointer is over the cards; three show, up to 8 wait (model/toastq.zig). One view per window, added while a card shows and
//! removed when none is left. A card never takes the keyboard: VoiceOver reads it once, and the tab, the agents popover and
//! its shortcut lead to the same place. Nothing animates, so Reduce Motion needs no case.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const toastq = @import("../model/toastq.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const sidebar = @import("sidebar.zig");
const tabdraw = @import("tabdraw.zig");
const geometry = @import("geometry.zig");
const a11y = @import("a11y.zig");
const manager = @import("../agent/manager.zig");
const notifications = @import("notifications.zig");
const control = @import("../agent/control.zig");
const runtime = @import("../ghostty/runtime.zig");
const ws = @import("../model/workspace.zig");

const Win = window.Win;
const gpa = std.heap.c_allocator;

const T = look.toast;

var q = toastq.Queue{};
const View = struct { uid: u64, view: objc.Object };
var views: std.ArrayList(View) = .empty;
var view_class: ?objc.Class = null;
/// The window whose cards the pointer is over, 0 for none.
var hovered: u64 = 0;

fn z(v: f64) f64 {
    return look.z(v);
}

/// An agent event in tab `tab` of `w`: it asks something, or it finished after `secs`. Shown only for a tab that is not in front.
pub fn show(w: *Win, tab: ws.Id, pane: ws.Id, agent: manager.Provider, kind: toastq.Kind, secs: i64) void {
    const wanted = if (kind == .finished) runtime.settings.toast_finished orelse runtime.settings.toasts else runtime.settings.toasts;
    if (!wanted or u.test_mode or w.dead) return;
    if (w.model.active == tab and u.app().getProperty(bool, "isActive")) return;
    var qb: [200]u8 = undefined;
    var lb: [260]u8 = undefined;
    const line = toastq.lineOf(&lb, control.providerName(agent), kind, if (kind == .needs_you) manager.questionIn(w.uid, pane, &qb) else "", secs);
    const id = q.push(w.uid, tab, pane, kind, w.model.displayTitle(tab), line) orelse return;
    // A full queue may have given up a card of another window.
    for (window.wins.items) |o| if (!o.dead) place(o);
    var sb: [340]u8 = undefined;
    a11y.announce(w.ns, std.fmt.bufPrint(&sb, "{s}. {s}", .{ w.model.displayTitle(tab), line }) catch line, kind == .needs_you);
    arm(id, kind.holdMs() orelse return);
}

/// After each look at the agents: a card goes when the agent it speaks of no longer waits (answered, closed, moved to another tab
/// or replaced), when its tab is in front, or when that tab is muted. Another agent of that tab that still waits then gets the card.
pub fn settle() void {
    var i: usize = 0;
    while (i < q.len) {
        const it = q.items[i];
        if (it.kind != .needs_you) {
            i += 1;
            continue;
        }
        const w = window.byUid(it.win) orelse {
            _ = q.remove(it.id);
            continue;
        };
        const front = w.model.active == it.tab and u.app().getProperty(bool, "isActive");
        if (front) manager.cardSeen(it.win, it.pane);
        if (!front and !notifications.isMuted(w, it.tab) and manager.waits(it.win, it.tab, it.pane)) {
            i += 1;
            continue;
        }
        _ = q.remove(it.id);
        place(w);
        showNext(w, it.tab);
        i = 0; // `show` puts its card in front
    }
}

/// Another agent of the tab that waits and was not seen yet gets the card.
fn showNext(w: *Win, tab: ws.Id) void {
    const o = manager.waitingIn(w.uid, tab) orelse return;
    if (!notifications.isMuted(w, tab)) show(w, tab, o.pane, o.provider, .needs_you, 0);
}

/// After a change of the tabs: a card of a closed tab, or of the tab now in front, has nothing left to say.
pub fn prune(w: *Win) void {
    var i: usize = 0;
    var any = false;
    const front = u.app().getProperty(bool, "isActive");
    while (i < q.len) {
        const it = q.items[i];
        if (it.win == w.uid and ((it.tab == w.model.active and front) or w.model.tab(it.tab) == null)) {
            if (it.kind == .needs_you) manager.cardSeen(it.win, it.pane);
            any = q.remove(it.id) or any;
        } else i += 1;
    }
    if (any) place(w);
}

const Expire = struct { id: u64 };

fn arm(id: u64, ms: i64) void {
    const ctx = gpa.create(Expire) catch return;
    ctx.* = .{ .id = id };
    u.onMainAfter(@intCast(ms), ctx, expireCb);
}

fn expireCb(c: ?*anyopaque) callconv(.c) void {
    const e: *Expire = @ptrCast(@alignCast(c.?));
    defer gpa.destroy(e);
    const win = for (q.items[0..q.len]) |it| {
        if (it.id == e.id) break it.win;
    } else return;
    // While the pointer rests on the cards none of them goes; asked again a second later.
    if (hovered == win) return arm(e.id, 1000);
    _ = q.remove(e.id);
    if (window.byUid(win)) |w| place(w);
}

fn viewOf(uid: u64) ?objc.Object {
    for (views.items) |v| if (v.uid == uid) return v.view;
    return null;
}

fn dropView(uid: u64) void {
    if (hovered == uid) hovered = 0;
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
        .{ "mouseEntered:", entered },
        .{ "mouseExited:", exited },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
    }, null);
    a11y.registerPress("toast:", axPress);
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

/// Creates, sizes or removes the window's card view to match the queue.
pub fn place(w: *Win) void {
    if (w.dead) return;
    const n = @min(q.count(w.uid), toastq.visible);
    if (n == 0) return dropView(w.uid);
    const hidden = q.hidden(w.uid);
    const v = viewOf(w.uid) orelse blk: {
        ensureClass();
        const nv = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = z(T.w), .h = z(T.h) }});
        nv.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
        nv.msgSend(void, "setAutoresizingMask:", .{@as(u64, 1 | 8)}); // flexible left and bottom margins: it keeps its distance from the right and top edges
        overlay.floatShadow(nv);
        const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x80 | 0x200), nv.value, @as(?*anyopaque, null) });
        nv.msgSend(void, "addTrackingArea:", .{area.value});
        area.msgSend(void, "release", .{}); // the view keeps its own reference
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
    var buf: [toastq.visible]toastq.Item = undefined;
    var cb: [toastq.visible]Card = undefined;
    const last = layout(q.shown(w.uid, &buf), &cb)[n - 1].r;
    const h = last.y + last.h + (if (hidden > 0) z(T.gap) + z(T.more_h) else 0);
    v.msgSend(void, "setFrame:", .{u.Rect{ .x = b.w - z(T.w) - z(T.edge), .y = b.h - geometry.titleRowH() - z(T.edge) - h, .w = z(T.w), .h = h }});
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Where the parts of a card are. The question may take two lines, and the card grows with it.
const Card = struct { r: u.Rect, open: u.Rect, x: u.Rect, line: u.Rect };

fn layout(items: []const toastq.Item, out: *[toastq.visible]Card) []Card {
    var y: f64 = 0;
    for (items, 0..) |*it, i| {
        const bw = @ceil(draw.textWidth(label(it.kind), z(look.font.label), .semibold)) + 2 * z(look.dialog.button_pad);
        const xx = z(T.w) - z(T.pad_x) - z(T.close);
        const tx = z(T.pad_x) + z(T.tile) + z(T.pad_y);
        const room = xx - z(6) - bw - z(T.pad_y) - tx;
        const one = draw.textHeight("A", room, z(look.font.label), .regular);
        const lh = @min(draw.textHeight(it.lineText(), room, z(look.font.label), .regular), 2 * one);
        const h = @max(z(T.h), 2 * z(T.pad_y) + z(T.title_h) + lh);
        const cy = y + h / 2;
        out[i] = .{
            .r = .{ .x = 0, .y = y, .w = z(T.w), .h = h },
            .open = .{ .x = xx - z(6) - bw, .y = cy - z(T.button) / 2, .w = bw, .h = z(T.button) },
            .x = .{ .x = xx, .y = cy - z(T.close) / 2, .w = z(T.close), .h = z(T.close) },
            .line = .{ .x = tx, .y = cy - (z(T.title_h) + lh) / 2 + z(T.title_h), .w = room, .h = lh + 2 },
        };
        y += h + z(T.gap);
    }
    return out[0..items.len];
}

fn label(kind: toastq.Kind) []const u8 {
    return if (kind == .needs_you) "Open" else "View";
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    var buf: [toastq.visible]toastq.Item = undefined;
    const items = q.shown(w.uid, &buf);
    const p = window.palette;
    const fill = overlay.ground(p);
    var cb: [toastq.visible]Card = undefined;
    const cards = layout(items, &cb);
    for (items, cards) |it, c| {
        overlay.panelBackground(c.r, z(look.popup.cardR()));
        const cy = c.r.y + c.r.h / 2;
        var fb: sidebar.FaceBuf = .{};
        if (sidebar.faceOf(w, it.tab, &fb)) |face| {
            var t = face;
            // The card keeps the state it was made for, also when the agent went on meanwhile.
            t.word = if (it.kind == .needs_you) .needs_you else .done;
            tabdraw.tile(t, tabdraw.Looks.of(&runtime.settings), z(T.pad_x) + z(T.tile) / 2, cy, z(T.tile), true, fill, p, look.z(1), 0);
        }
        draw.textMid(it.titleText(), c.line.x, c.line.y - z(T.title_h) / 2, c.line.w, z(look.font.body), p.text, .semibold);
        draw.textWrapped(it.lineText(), c.line, z(look.font.label), p.secondary, .regular);
        draw.button(c.open, label(it.kind), z(look.font.label), z(look.corner), if (it.kind == .needs_you) .primary else .normal, false, p);
        draw.symbolAt("xmark", c.x.x + c.x.w / 2, cy, z(look.font.caption), look.weight.regular, p.secondary, 1);
    }
    const hidden = q.hidden(w.uid);
    if (hidden > 0) {
        var mb: [32]u8 = undefined;
        const t = std.fmt.bufPrint(&mb, "+{d} more", .{hidden}) catch return;
        const last = cards[cards.len - 1].r;
        draw.textMid(t, z(8), last.y + last.h + z(T.gap) + z(T.more_h) / 2, z(T.w), z(look.font.caption), p.secondary, .regular);
    }
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

/// The cross dismisses a card; its button, or a click anywhere else on it, opens the tab.
fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pt = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    var buf: [toastq.visible]toastq.Item = undefined;
    var cb: [toastq.visible]Card = undefined;
    const items = q.shown(w.uid, &buf);
    for (items, layout(items, &cb)) |it, c| {
        if (inRect(c.r, pt)) return use(w, it, !inRect(c.x, pt));
    }
}

fn use(w: *Win, it: toastq.Item, go: bool) void {
    _ = q.remove(it.id);
    if (it.kind == .needs_you) manager.cardSeen(it.win, it.pane);
    place(w);
    if (w.model.tab(it.tab) == null) return;
    if (!go) return if (it.kind == .needs_you) showNext(w, it.tab);
    w.model.select(it.tab);
    window.changed(w);
}

fn entered(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winOf(self)) |w| hovered = w.uid;
}

fn exited(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    hovered = 0;
}

// VoiceOver: each card is read once when it comes, and can be found again as a group of a text and two buttons.

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Agent notices").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const w = winOf(self) orelse return null;
    var buf: [toastq.visible]toastq.Item = undefined;
    const items = q.shown(w.uid, &buf);
    var specs: [3 * toastq.visible]a11y.Spec = undefined;
    var words: [toastq.visible][3][200]u8 = undefined;
    var ids: [toastq.visible][2][32]u8 = undefined;
    var n: usize = 0;
    var cb: [toastq.visible]Card = undefined;
    for (items, layout(items, &cb), 0..) |it, c, i| {
        const t = it.titleText();
        specs[n] = .{ .role = a11y.roles.text, .label = std.fmt.bufPrint(&words[i][0], "{s}. {s}", .{ t, it.lineText() }) catch t, .rect = c.r };
        specs[n + 1] = .{ .role = a11y.roles.button, .label = std.fmt.bufPrint(&words[i][1], "{s} {s}", .{ label(it.kind), t }) catch label(it.kind), .rect = c.open, .ident = std.fmt.bufPrint(&ids[i][0], "toast:o{d}", .{it.id}) catch "" };
        specs[n + 2] = .{ .role = a11y.roles.button, .label = std.fmt.bufPrint(&words[i][2], "Dismiss {s}", .{t}) catch "Dismiss", .rect = c.x, .ident = std.fmt.bufPrint(&ids[i][1], "toast:x{d}", .{it.id}) catch "" };
        n += 3;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

fn axPress(rest: []const u8) void {
    if (rest.len < 2) return;
    const id = std.fmt.parseInt(u64, rest[1..], 10) catch return;
    for (q.items[0..q.len]) |it| if (it.id == id) {
        if (window.byUid(it.win)) |w| use(w, it, rest[0] == 'o');
        return;
    };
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
