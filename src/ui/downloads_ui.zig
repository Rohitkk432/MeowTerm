//! The downloads indicator and its list. A small pill sits at the bottom left of each window (over the
//! sidebar's foot) while something is queued, downloading, being checked or has failed, or an update is
//! ready: a progress ring and a count. Clicking it opens MeowTerm's own modal listing every item with its
//! size, a progress bar, speed, state, and Cancel or Retry. Idle: the pill is hidden. The model is
//! model/download.zig; the transfers are app/downloader.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const theme = @import("theme.zig");
const draw = @import("draw.zig");
const wnd = @import("window.zig");
const overlay = @import("overlay.zig");
const lay = @import("overlay_layout.zig");
const downloader = @import("../app/downloader.zig");
const updater = @import("../app/updater.zig");
const dl = @import("../model/download.zig");
const update_ui = @import("update_ui.zig");
const Win = wnd.Win;
const gpa = std.heap.c_allocator;

const pill_h: f64 = 28;
const pill_pad: f64 = 10;
const ring_d: f64 = 14;
const ring_w: f64 = 2;
const edge_gap: f64 = 10;

const Pill = struct { win: *Win, view: objc.Object, hot: bool = false };
var pills: std.ArrayList(*Pill) = .empty;
var pill_class: ?objc.Class = null;

// The pill

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn pillOf(self: u.Id) ?*Pill {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

/// Whether the pill shows: live or failed downloads, or an update waiting for a restart.
pub fn shouldShow() bool {
    return downloader.mgr.visible() or updater.phase == .ready;
}

fn labelText(buf: []u8) []const u8 {
    const m = &downloader.mgr;
    const live = m.liveCount();
    const failed = m.failedCount();
    if (live > 0 and failed > 0) return std.fmt.bufPrint(buf, "{d} downloading, {d} failed", .{ live, failed }) catch "";
    if (live > 0) return std.fmt.bufPrint(buf, "{d} {s}", .{ live, if (live == 1) "download" else "downloads" }) catch "";
    if (failed > 0) return std.fmt.bufPrint(buf, "{d} failed", .{failed}) catch "";
    return "Update ready";
}

fn compact(w: *Win) bool {
    return w.collapsed;
}

fn pillWidth(w: *Win) f64 {
    if (compact(w)) return look.z(pill_h);
    var b: [64]u8 = undefined;
    const tw = draw.textWidth(labelText(&b), look.z(look.font.label), .medium);
    const full = look.z(pill_pad) * 2 + look.z(ring_d) + look.z(look.space.md) + tw;
    const room = @max(look.z(pill_h), w.currentWidth() - 2 * look.z(edge_gap));
    return @min(full, room);
}

fn pillDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = pillOf(self) orelse return;
    const w = p.win;
    const pal = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const m = &downloader.mgr;
    const failed_only = m.liveCount() == 0 and m.failedCount() > 0;
    draw.fillRound(b, b.h / 2, if (p.hot) pal.surface_hover else pal.surface, 1);
    draw.strokeRound(b, b.h / 2, pal.text, look.alpha.border_focused, look.stroke.hairline);
    const d = look.z(ring_d);
    const cx = if (compact(w)) b.w / 2 else look.z(pill_pad) + d / 2;
    const tint = if (failed_only) pal.danger else pal.accent;
    draw.ringProgress(cx, b.h / 2, d, if (m.liveCount() > 0) m.overall() else null, tint, pal.text, look.z(ring_w));
    if (!compact(w)) {
        var tb: [64]u8 = undefined;
        const text = labelText(&tb);
        const x = cx + d / 2 + look.z(look.space.md);
        draw.textMid(text, x, b.h / 2, b.w - x - look.z(look.space.md), look.z(look.font.label), if (failed_only) pal.danger else pal.text, .medium);
    }
    // A staged update waits for a restart: a dot on the corner.
    if (updater.phase == .ready) {
        const dd = look.z(8);
        draw.fillDot(b.w - dd / 2 - 1, dd / 2 + 1, dd + 3, pal.background);
        draw.fillDot(b.w - dd / 2 - 1, dd / 2 + 1, dd, pal.accent);
    }
}

fn pillDown(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const p = pillOf(self) orelse return;
    // Only an update waiting, nothing in the list: its own window is the useful one.
    if (downloader.mgr.items.items.len == 0) return update_ui.showModal(p.win);
    openList(p.win);
}

fn pillHover(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const p = pillOf(self) orelse return;
    p.hot = u.obj(ev).getProperty(u64, "type") == 8; // mouse entered
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn pillTip(self: u.Id, _: u.Point) ?[]const u8 {
    _ = self;
    return if (downloader.mgr.items.items.len == 0) "An update is ready" else "Downloads";
}

fn ensurePillClass() objc.Class {
    return pill_class orelse blk: {
        pill_class = u.defineClass("NSView", "MTDownloadsPill", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", pillDraw },
            .{ "mouseDown:", pillDown },
            .{ "mouseEntered:", pillHover },
            .{ "mouseExited:", pillHover },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        break :blk pill_class.?;
    };
}

fn pillFor(w: *Win) ?*Pill {
    for (pills.items) |p| if (p.win == w) return p;
    return null;
}

/// Called once when a window is made: the pill is created hidden, as a subview of the window's root view.
pub fn attach(w: *Win) void {
    if (pillFor(w) != null) return;
    const cls = ensurePillClass();
    const p = gpa.create(Pill) catch return;
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 10, .h = 10 }});
    p.* = .{ .win = w, .view = view };
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    // Stays at the bottom left when the window is resized: flexible right and top margins.
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 4 | 8)});
    view.msgSend(void, "setHidden:", .{true});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    overlay.registerUndoableTooltip(view, pillTip); // `windowClosed` unregisters it
    w.root.msgSend(void, "addSubview:", .{view.value});
    pills.append(gpa, p) catch {};
    place(w);
}

pub fn windowClosed(w: *Win) void {
    for (pills.items, 0..) |p, i| if (p.win == w) {
        p.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        overlay.unregisterTooltip(p.view);
        p.view.msgSend(void, "removeFromSuperview", .{});
        _ = pills.orderedRemove(i);
        gpa.destroy(p);
        break;
    };
    if (list_win == w) overlay.closePopover(w.ns);
}

/// Sizes and places the pill (and shows or hides it) after a change of the model, the sidebar or the zoom.
pub fn place(w: *Win) void {
    const p = pillFor(w) orelse return;
    const show = shouldShow();
    p.view.msgSend(void, "setHidden:", .{!show});
    if (!show) return;
    const inset = look.z(look.space.panel_inset);
    const h = look.z(pill_h);
    p.view.msgSend(void, "setFrame:", .{u.Rect{ .x = inset + look.z(edge_gap), .y = inset + look.z(edge_gap), .w = pillWidth(w), .h = h }});
    p.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Every window's pill, and the list when it is open, follow the model.
pub fn refreshAll() void {
    for (pills.items) |p| place(p.win);
    if (list_view) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
}

// The list

const row_h: f64 = 62;
const list_w: f64 = 460;
const head_h: f64 = 50;
const foot_h: f64 = 24;
const pad: f64 = 16;
const btn_w: f64 = 68;
const btn_h: f64 = 24;
const max_rows = 6;

const Act = enum { cancel, retry, dismiss };
const Hit = struct { row: usize, act: Act };

var list_view: ?objc.Object = null;
var list_win: ?*Win = null;
var list_cap: usize = 1;
var list_hot: ?Hit = null;
var list_class: ?objc.Class = null;

fn listHeight() f64 {
    return head_h + @as(f64, @floatFromInt(list_cap)) * row_h + foot_h;
}

/// The buttons a row shows, right to left.
fn actsOf(it: *const dl.Item, out: *[2]Act) []const Act {
    switch (it.state) {
        .queued, .downloading => {
            out[0] = .cancel;
            return out[0..1];
        },
        .failed => {
            out[0] = .dismiss;
            out[1] = .retry;
            return out[0..2];
        },
        .cancelled => {
            out[0] = .retry;
            return out[0..1];
        },
        else => return out[0..0],
    }
}

fn actLabel(a: Act) []const u8 {
    return switch (a) {
        .cancel => "Cancel",
        .retry => "Retry",
        .dismiss => "Dismiss",
    };
}

fn btnRect(row: usize, slot: usize) u.Rect {
    const y = head_h + @as(f64, @floatFromInt(row)) * row_h + 10;
    return .{ .x = list_w - pad - btn_w - @as(f64, @floatFromInt(slot)) * (btn_w + 6), .y = y, .w = btn_w, .h = btn_h };
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn hitAt(p: u.Point) ?Hit {
    const items = downloader.mgr.items.items;
    for (items[0..@min(items.len, list_cap)], 0..) |*it, row| {
        var ab: [2]Act = undefined;
        for (actsOf(it, &ab), 0..) |a, slot| if (inRect(btnRect(row, slot), p)) return .{ .row = row, .act = a };
    }
    return null;
}

fn listDraw(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const pal = wnd.palette;
    draw.textMid("Downloads", pad, head_h / 2 + 2, list_w - 2 * pad, look.z(look.font.title2), pal.text, .rounded_semibold);
    draw.fillRect(.{ .x = pad, .y = head_h - 1, .w = list_w - 2 * pad, .h = 1 }, pal.text, look.alpha.border);
    const items = downloader.mgr.items.items;
    if (items.len == 0) {
        draw.textMid("Nothing is downloading.", pad, head_h + row_h / 2, list_w - 2 * pad, look.z(look.font.body), pal.secondary, .regular);
        return;
    }
    for (items[0..@min(items.len, list_cap)], 0..) |*it, row| drawRow(it, row, pal);
    if (items.len > list_cap) {
        var b: [32]u8 = undefined;
        const t = std.fmt.bufPrint(&b, "{d} more not shown", .{items.len - list_cap}) catch "";
        draw.textMid(t, pad, listHeight() - foot_h / 2, list_w, look.z(look.font.caption), pal.tertiary, .regular);
    }
}

fn drawRow(it: *const dl.Item, row: usize, pal: theme.Palette) void {
    const top = head_h + @as(f64, @floatFromInt(row)) * row_h;
    var ab: [2]Act = undefined;
    const acts = actsOf(it, &ab);
    const text_w = list_w - 2 * pad - @as(f64, @floatFromInt(acts.len)) * (btn_w + 6) - 4;
    draw.textMid(it.name, pad, top + 20, text_w, look.z(look.font.body), pal.text, .semibold);
    var db: [160]u8 = undefined;
    const detail = dl.detail(&db, it);
    const dc = if (it.state == .failed) pal.danger else pal.secondary;
    draw.textMid(detail, pad, top + 38, text_w, look.z(look.font.caption), dc, .regular);
    // State at the right when there is no button to show: Done, Verifying.
    if (acts.len == 0) {
        const s = it.state.label();
        const sw = draw.textWidth(s, look.z(look.font.label), .medium);
        draw.textMid(s, list_w - pad - sw, top + 20, sw + 2, look.z(look.font.label), if (it.state == .done) pal.success else pal.secondary, .medium);
    }
    // The bar.
    const bar = u.Rect{ .x = pad, .y = top + 50, .w = list_w - 2 * pad, .h = 4 };
    draw.fillCapsule(bar, pal.text, 0.12);
    const f = it.fraction();
    const fill_c = if (it.state == .failed) pal.danger else if (it.state == .done) pal.success else pal.accent;
    if (f) |x| {
        if (x > 0) draw.fillCapsule(.{ .x = bar.x, .y = bar.y, .w = @max(bar.h, bar.w * x), .h = bar.h }, fill_c, 1);
    } else if (it.state == .downloading) {
        // Size unknown: a short band that moves with the bytes received.
        const phase = @as(f64, @floatFromInt(it.done % 2_000_000)) / 2_000_000.0;
        const bw = bar.w * 0.25;
        draw.fillCapsule(.{ .x = bar.x + (bar.w - bw) * phase, .y = bar.y, .w = bw, .h = bar.h }, fill_c, 1);
    }
    for (acts, 0..) |a, slot| {
        const hot = if (list_hot) |h| h.row == row and h.act == a else false;
        const r = btnRect(row, slot);
        draw.button(r, actLabel(a), look.z(look.font.label), look.radius.chip, if (a == .retry) .primary else .normal, hot, pal);
    }
}

fn listPoint(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn listMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(listPoint(self, ev));
    const same = if (h) |a| (if (list_hot) |b| a.row == b.row and a.act == b.act else false) else list_hot == null;
    if (!same) {
        list_hot = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn listDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(listPoint(self, ev)) orelse return;
    const items = downloader.mgr.items.items;
    if (h.row >= items.len) return;
    const it = &items[h.row];
    const id = it.id;
    const is_update = it.owner == .update;
    list_hot = null;
    switch (h.act) {
        .cancel => if (is_update) updater.cancelDownload() else downloader.cancel(id),
        .retry => if (is_update) updater.retryDownload() else downloader.retry(id),
        .dismiss => downloader.dismiss(id),
    }
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn listKey(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    // Escape closes.
    if (u.obj(ev).getProperty(u16, "keyCode") == 53) if (list_win) |w| overlay.closePopover(w.ns);
}

fn listClosed(ctx: ?*anyopaque) void {
    // Ends the +1 of `alloc`. The context is the view this panel was opened with: showPopover can close an older
    // panel (and call this for it) after the global already points at the new view. The panel still holds the view
    // while this runs (it is released after the callback), so this cannot free it inside its own handler. When
    // showPopover failed the view was never added and this frees it.
    if (ctx != null) objc.Object.fromId(ctx).msgSend(void, "release", .{});
    // Only the popover that still owns the globals clears them (an older one closed by showPopover must not null the new).
    if (list_view) |v| if (v.value == objc.Object.fromId(ctx).value) {
        list_view = null;
        list_win = null;
        list_hot = null;
    };
}

pub fn openList(w: *Win) void {
    const cls = list_class orelse blk: {
        list_class = u.defineClass("NSView", "MTDownloadsList", null, .{
            .{ "isFlipped", yes },
            .{ "drawRect:", listDraw },
            .{ "mouseDown:", listDown },
            .{ "mouseMoved:", listMoved },
            .{ "keyDown:", listKey },
            .{ "acceptsFirstResponder", yes },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        break :blk list_class.?;
    };
    list_cap = std.math.clamp(downloader.mgr.items.items.len, 1, max_rows);
    list_win = w;
    list_hot = null;
    const h = listHeight();
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = list_w, .h = h }});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    const hb = overlay.hostFor(w.ns) orelse return;
    const r = lay.centered(list_w, h, overlay.hostBounds(hb));
    list_view = view;
    if (!overlay.showPopover(w.ns, view, r, true, view.value, listClosed)) listClosed(view.value);
}
