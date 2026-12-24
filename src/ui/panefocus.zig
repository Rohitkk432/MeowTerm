//! Which split pane has focus (round 2, 3c-A and 3k-A). Over every unfocused pane of a split a see-through layer of the
//! window's backdrop colour dims its content (`pane-dim` percent kept; 100 is off), and one outline marks the focused
//! pane. When focus moves, the old outline fades out and the new one fades in over 150 ms with a Core Animation opacity
//! change, which the render server runs: no timer and no per-frame work here. Under Reduce Motion the outline jumps.
//! The views take no mouse events. They are created on the first split, kept in a small pool, and freed with the window.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const draw = @import("draw.zig");
const look = @import("look.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const runtime = @import("../ghostty/runtime.zig");
const ws = @import("../model/workspace.zig");

const Win = window.Win;
const gpa = std.heap.c_allocator;
const max_panes = 8;

pub const State = struct {
    dims: [max_panes]objc.Object = undefined,
    dim_n: usize = 0,
    /// Hash of the backdrop colour and `pane-dim` the dim layers were painted with: the CGColor is made only when it changes.
    dim_key: u64 = 0,
    rings: [2]?objc.Object = .{ null, null },
    ring_i: usize = 0,
    ids: [max_panes]ws.Id = undefined,
    rects: [max_panes]u.Rect = undefined,
    n: usize = 0,
    ring_pane: ws.Id = 0,
    ring_shown: bool = false,
    dim_pct: u32 = 100,
    /// How many terminals the window had at the last raise: a new one is a view above the layers.
    surf_n: usize = 0,
};

var fx_class: ?objc.Class = null;

fn nilHit(_: u.Id, _: u.Sel, _: u.Point) callconv(.c) u.Id {
    return null;
}

fn newFx(w: *Win) objc.Object {
    const cls = fx_class orelse blk: {
        fx_class = u.defineClass("NSView", "MTPaneFx", null, .{.{ "hitTest:", nilHit }}, null);
        break :blk fx_class.?;
    };
    const v = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 1, .h = 1 }});
    v.msgSend(void, "setWantsLayer:", .{true});
    v.msgSend(void, "setHidden:", .{true});
    w.container.msgSend(void, "addSubview:", .{v.value});
    v.msgSend(void, "release", .{}); // the container keeps its own reference
    return v;
}

fn stateOf(w: *Win) ?*State {
    if (w.focus_fx) |p| return @ptrCast(@alignCast(p));
    const s = gpa.create(State) catch return null;
    s.* = .{};
    w.focus_fx = s;
    return s;
}

/// The window is closing: the container frees its views, so only the state goes.
pub fn destroy(w: *Win) void {
    if (w.focus_fx) |p| gpa.destroy(@as(*State, @ptrCast(@alignCast(p))));
    w.focus_fx = null;
}

fn setAlpha(v: objc.Object, a: f64, animated: bool) void {
    if (!animated) return v.msgSend(void, "setAlphaValue:", .{a});
    const ctx = u.cls("NSAnimationContext");
    ctx.msgSend(void, "beginGrouping", .{});
    ctx.msgSend(objc.Object, "currentContext", .{}).msgSend(void, "setDuration:", .{@as(f64, 0.15)});
    v.msgSend(objc.Object, "animator", .{}).msgSend(void, "setAlphaValue:", .{a});
    ctx.msgSend(void, "endGrouping", .{});
}

/// A view added after the dim layers (a new split's terminal) would hide them: bring `v` to the front when it is not there.
fn raise(w: *Win, s: *State, v: objc.Object, fresh: bool) void {
    if (!fresh and s.surf_n == w.surfaces.count()) return;
    const last = w.container.getProperty(objc.Object, "subviews").msgSend(objc.Object, "lastObject", .{});
    if (last.value == v.value) return;
    w.container.msgSend(void, "addSubview:positioned:relativeTo:", .{ v.value, @as(i64, 1), @as(?*anyopaque, null) });
}

fn colorLayer(v: objc.Object, c: anytype, a: f64) void {
    const l = v.getProperty(objc.Object, "layer");
    l.msgSend(void, "setBackgroundColor:", .{draw.col(c, a).getProperty(?*anyopaque, "CGColor")});
}

/// After a layout of the active tab: `ids` and `rects` are its panes (view coordinates). Fewer than two panes, or the
/// feature off, clears everything.
pub fn apply(w: *Win, ids: []const ws.Id, rects: []const u.Rect) void {
    const cfg = &runtime.settings;
    const s = stateOf(w) orelse return;
    const n = @min(ids.len, max_panes);
    if (n < 2) return clear(w);
    @memcpy(s.ids[0..n], ids[0..n]);
    @memcpy(s.rects[0..n], rects[0..n]);
    s.n = n;
    s.dim_pct = cfg.pane_dim;
    place(w, s, false);
}

pub fn clear(w: *Win) void {
    const s = stateOf(w) orelse return;
    s.n = 0;
    for (s.dims[0..s.dim_n]) |d| d.msgSend(void, "setHidden:", .{true});
    for (s.rings) |r| if (r) |v| v.msgSend(void, "setHidden:", .{true});
    s.ring_shown = false;
    s.ring_pane = 0;
}

/// The active pane of the tab changed without a layout (a click on another pane).
pub fn focusMoved(w: *Win) void {
    const s = stateOf(w) orelse return;
    if (s.n < 2) return;
    place(w, s, true);
}

fn place(w: *Win, s: *State, animate: bool) void {
    const cfg = &runtime.settings;
    const active = w.activePane() orelse 0;
    // The dim layers: one per unfocused pane.
    var used: usize = 0;
    defer s.surf_n = w.surfaces.count();
    const dim_on = cfg.pane_dim < 100 and !w.panel_focus;
    const dim_alpha = 1.0 - @as(f64, @floatFromInt(cfg.pane_dim)) / 100.0;
    var kh = std.hash.Wyhash.init(cfg.pane_dim);
    kh.update(std.mem.asBytes(&window.palette.backdrop));
    kh.update(std.mem.asBytes(&window.palette.accent));
    const key = kh.final();
    if (s.dim_key != key) {
        for (s.dims[0..s.dim_n]) |d| colorLayer(d, window.palette.backdrop, dim_alpha);
        // A theme change while one pane stays active: the ring takes the new accent too.
        for (s.rings) |r| if (r) |v| v.getProperty(objc.Object, "layer").msgSend(void, "setBorderColor:", .{draw.col(window.palette.accent, 0.9).getProperty(?*anyopaque, "CGColor")});
        s.dim_key = key;
    }
    for (s.ids[0..s.n], s.rects[0..s.n]) |id, r| {
        if (!dim_on or id == active) continue;
        var fresh = false;
        if (used == s.dim_n) {
            s.dims[used] = newFx(w);
            s.dim_n += 1;
            fresh = true;
        }
        const v = s.dims[used];
        v.msgSend(void, "setFrame:", .{r});
        if (fresh) colorLayer(v, window.palette.backdrop, dim_alpha);
        v.msgSend(void, "setHidden:", .{false});
        raise(w, s, v, fresh);
        used += 1;
    }
    for (s.dims[used..s.dim_n]) |d| d.msgSend(void, "setHidden:", .{true});
    // The outline, where no caption marks the pane.
    if (!cfg.focus_fade or w.cap_used > 0) {
        for (s.rings) |r| if (r) |v| v.msgSend(void, "setHidden:", .{true});
        s.ring_shown = false;
        return;
    }
    var at: ?u.Rect = null;
    for (s.ids[0..s.n], s.rects[0..s.n]) |id, r| if (id == active) {
        at = r;
    };
    const rect = at orelse return;
    if (s.ring_shown and s.ring_pane == active) {
        // The same pane: only its frame may have moved.
        if (s.rings[s.ring_i]) |v| v.msgSend(void, "setFrame:", .{rect});
        return;
    }
    const fade = animate and s.ring_shown and !overlay.reduceMotion();
    const next = 1 - s.ring_i;
    var ring_fresh = false;
    const new_view = s.rings[next] orelse blk: {
        ring_fresh = true;
        const v = newFx(w);
        const l = v.getProperty(objc.Object, "layer");
        l.msgSend(void, "setBorderWidth:", .{@as(f64, 1.5)});
        l.msgSend(void, "setBorderColor:", .{draw.col(window.palette.accent, 0.9).getProperty(?*anyopaque, "CGColor")});
        s.rings[next] = v;
        break :blk v;
    };
    if (s.rings[next]) |v| v.getProperty(objc.Object, "layer").msgSend(void, "setBorderColor:", .{draw.col(window.palette.accent, 0.9).getProperty(?*anyopaque, "CGColor")});
    new_view.msgSend(void, "setFrame:", .{rect});
    new_view.msgSend(void, "setHidden:", .{false});
    raise(w, s, new_view, ring_fresh);
    if (fade) {
        setAlpha(new_view, 0, false);
        setAlpha(new_view, 1, true);
        if (s.rings[s.ring_i]) |old| setAlpha(old, 0, true);
    } else {
        setAlpha(new_view, 1, false);
        if (s.rings[s.ring_i]) |old| {
            setAlpha(old, 0, false);
            old.msgSend(void, "setHidden:", .{true});
        }
    }
    s.ring_i = next;
    s.ring_pane = active;
    s.ring_shown = true;
}
