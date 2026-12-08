//! MeowTerm's own controls for the settings window, drawn by hand in the app's look (no NSSwitch, NSSlider or bezel
//! buttons): a switch, a segmented control, a slider, a button and a text field. One view class holds the state of
//! every kind. A control tells its owner through `Callback(ctx, value, final)`: a switch gives 0 or 1, a segmented
//! control the index, a slider its value (`final` is false while the thumb is dragged), a button 0.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");

const gpa = std.heap.c_allocator;

pub const Callback = *const fn (ctx: ?*anyopaque, value: f64, final: bool) void;

pub const Kind = enum { toggle, segmented, slider, button };

/// Controls made and freed so far: a debug counter (`live()`), to see that a rebuilt page gives its controls back.
var made = std.atomic.Value(u32).init(0);
var freed = std.atomic.Value(u32).init(0);

pub fn live() u32 {
    return made.load(.monotonic) -% freed.load(.monotonic);
}

const St = struct {
    kind: Kind,
    labels: []const []const u8 = &.{},
    sel: usize = 0,
    on: bool = false,
    min: f64 = 0,
    max: f64 = 1,
    step: f64 = 1,
    val: f64 = 0,
    btn: draw.ButtonKind = .normal,
    enabled: bool = true,
    hover: i32 = -1,
    pressed: bool = false,
    dragging: bool = false,
    ctx: ?*anyopaque = null,
    cb: Callback,
};

var class: ?objc.Class = null;
var field_class: ?objc.Class = null;

const font_size = look.font.label;
const thumb_d: f64 = 16;
const track_h: f64 = 4;
pub const switch_w: f64 = 38;
pub const switch_h: f64 = 22;
pub const seg_h: f64 = 24;
pub const seg_pad: f64 = 14;

fn stOf(self: u.Id) ?*St {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn ensure() void {
    if (class != null) return;
    class = u.defineClass("NSView", "MTSetCtl", "mt_ptr", .{
        .{ "isFlipped", yes },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseDragged:", mouseDragged },
        .{ "mouseUp:", mouseUp },
        .{ "mouseMoved:", mouseMoved },
        .{ "mouseEntered:", mouseMoved },
        .{ "mouseExited:", mouseExited },
        .{ "acceptsFirstMouse:", yesArg },
        .{ "dealloc", dealloc },
    }, null);
    field_class = u.defineClass("NSView", "MTSetField", null, .{ .{ "isFlipped", yes }, .{ "drawRect:", fieldDraw } }, null);
}

/// The last release of a control frees the state `make` allocated for it, and the label copies of a button or a
/// segmented control (`gpa`-owned, see `button`, `segmented`).
fn dealloc(self: u.Id, _: u.Sel) callconv(.c) void {
    if (stOf(self)) |st| {
        for (st.labels) |l| gpa.free(l);
        if (st.labels.len > 0) gpa.free(st.labels);
        gpa.destroy(st);
        _ = freed.fetchAdd(1, .monotonic);
        u.obj(self).setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    }
    u.obj(self).msgSendSuper(u.cls("NSView"), void, "dealloc", .{});
}

/// Returns the control autoreleased: the caller adds it to a superview, which keeps it. A control that is never added is freed.
fn make(frame: u.Rect, st: St) objc.Object {
    ensure();
    const p = gpa.create(St) catch unreachable;
    p.* = st;
    _ = made.fetchAdd(1, .monotonic);
    const v = class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    // The view keeps its own reference to the area; ours (from alloc) ends here.
    area.msgSend(void, "release", .{});
    return v.msgSend(objc.Object, "autorelease", .{});
}

pub fn toggle(frame: u.Rect, on: bool, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, .{ .kind = .toggle, .on = on, .ctx = ctx, .cb = cb });
}

/// Labels are copied; `sel` is the picked one.
pub fn segmented(frame: u.Rect, labels: []const []const u8, sel: usize, ctx: ?*anyopaque, cb: Callback) objc.Object {
    const copy = gpa.alloc([]const u8, labels.len) catch unreachable;
    for (labels, 0..) |l, i| copy[i] = gpa.dupe(u8, l) catch "";
    return make(frame, .{ .kind = .segmented, .labels = copy, .sel = sel, .ctx = ctx, .cb = cb });
}

pub fn slider(frame: u.Rect, min: f64, max: f64, step: f64, value: f64, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, .{ .kind = .slider, .min = min, .max = max, .step = step, .val = std.math.clamp(value, min, max), .ctx = ctx, .cb = cb });
}

pub fn button(frame: u.Rect, label: []const u8, kind: draw.ButtonKind, ctx: ?*anyopaque, cb: Callback) objc.Object {
    const copy = gpa.alloc([]const u8, 1) catch unreachable;
    copy[0] = gpa.dupe(u8, label) catch "";
    return make(frame, .{ .kind = .button, .labels = copy, .btn = kind, .ctx = ctx, .cb = cb });
}

pub fn setEnabled(v: objc.Object, on: bool) void {
    const st = stOf(v.value) orelse return;
    if (st.enabled == on) return;
    st.enabled = on;
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

pub fn setOn(v: objc.Object, on: bool) void {
    const st = stOf(v.value) orelse return;
    st.on = on;
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Width a segmented control needs for these labels.
pub fn segmentedWidth(labels: []const []const u8) f64 {
    var w: f64 = 4;
    for (labels) |l| w += draw.textWidth(l, font_size, .medium) + seg_pad * 2;
    return w;
}

const snap = @import("../model/settings.zig").snap;

// Drawing

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const st = stOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = wnd.palette;
    const dim: f64 = if (st.enabled) 1 else 0.4;
    switch (st.kind) {
        .toggle => {
            const r = u.Rect{ .x = b.w - switch_w, .y = (b.h - switch_h) / 2, .w = switch_w, .h = switch_h };
            if (st.on) draw.fillRound(r, switch_h / 2, p.accent, dim) else {
                draw.fillRound(r, switch_h / 2, p.text, 0.16 * dim);
                draw.strokeRound(r, switch_h / 2, p.text, 0.12 * dim, look.stroke.hairline);
            }
            const d = switch_h - 4;
            const kx = if (st.on) r.x + r.w - 2 - d / 2 else r.x + 2 + d / 2;
            draw.fillDot(kx, r.y + r.h / 2, d, .{ .r = 1, .g = 1, .b = 1 });
            draw.strokeDot(kx, r.y + r.h / 2, d, p.text, 0.18, look.stroke.hairline);
        },
        .segmented => {
            draw.fillRound(b, look.radius.control, p.surface_raised, dim);
            draw.strokeRound(b, look.radius.control, p.text, look.alpha.border * dim, look.stroke.hairline);
            var x: f64 = 2;
            for (st.labels, 0..) |l, i| {
                const w = draw.textWidth(l, font_size, .medium) + seg_pad * 2;
                const seg = u.Rect{ .x = x, .y = 2, .w = w, .h = b.h - 4 };
                const on = i == st.sel;
                if (on) draw.fillRound(seg, look.radius.control - 2, p.accent, 0.95 * dim) else if (st.hover == @as(i32, @intCast(i)) and st.enabled) draw.fillRound(seg, look.radius.control - 2, p.surface_hover, 1);
                const c = if (on) accentText(p) else if (st.hover == @as(i32, @intCast(i))) p.text else p.secondary;
                draw.textMid(l, x + seg_pad, b.h / 2, w, font_size, c, .medium);
                x += w;
            }
        },
        .slider => {
            const half = thumb_d / 2;
            const ty = b.h / 2;
            const frac = if (st.max > st.min) (st.val - st.min) / (st.max - st.min) else 0;
            const x = half + frac * (b.w - thumb_d);
            draw.fillRound(.{ .x = half, .y = ty - track_h / 2, .w = b.w - thumb_d, .h = track_h }, track_h / 2, p.text, 0.16 * dim);
            draw.fillRound(.{ .x = half, .y = ty - track_h / 2, .w = x - half, .h = track_h }, track_h / 2, p.accent, dim);
            draw.fillDot(x, ty, thumb_d, .{ .r = 1, .g = 1, .b = 1 });
            draw.strokeDot(x, ty, thumb_d, p.text, 0.2, look.stroke.hairline);
            if (st.dragging) draw.strokeDot(x, ty, thumb_d, p.accent, 0.9, 2);
        },
        .button => {
            if (!st.enabled) {
                draw.fillRound(b, look.radius.control, p.surface, 0.5);
                draw.strokeRound(b, look.radius.control, p.text, look.alpha.border * 0.5, look.stroke.hairline);
                const tw = @min(draw.textWidth(st.labels[0], font_size, .medium), b.w);
                draw.textMid(st.labels[0], (b.w - tw) / 2, b.h / 2, tw + 4, font_size, p.tertiary, .medium);
                return;
            }
            draw.button(b, st.labels[0], font_size, look.radius.control, st.btn, st.hover == 0 or st.pressed, p);
        },
    }
}

/// Text on the accent fill: the dark or light colour that reads on it.
fn accentText(p: theme.Palette) theme.Color {
    return p.accent_fg;
}

// Mouse

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn segAt(st: *const St, x: f64) i32 {
    var sx: f64 = 2;
    for (st.labels, 0..) |l, i| {
        const w = draw.textWidth(l, font_size, .medium) + seg_pad * 2;
        if (x >= sx and x < sx + w) return @intCast(i);
        sx += w;
    }
    return -1;
}

fn sliderValue(st: *const St, b: u.Rect, x: f64) f64 {
    const half = thumb_d / 2;
    const frac = std.math.clamp((x - half) / @max(b.w - thumb_d, 1), 0, 1);
    return snap(st.min + frac * (st.max - st.min), st.min, st.max, st.step);
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    if (!st.enabled) return;
    const p = pointOf(self, ev);
    const v = u.obj(self);
    switch (st.kind) {
        .toggle => {
            st.on = !st.on;
            v.msgSend(void, "setNeedsDisplay:", .{true});
            st.cb(st.ctx, if (st.on) 1 else 0, true);
        },
        .segmented => {
            const i = segAt(st, p.x);
            if (i < 0 or @as(usize, @intCast(i)) == st.sel) return;
            st.sel = @intCast(i);
            v.msgSend(void, "setNeedsDisplay:", .{true});
            st.cb(st.ctx, @floatFromInt(i), true);
        },
        .slider => {
            st.dragging = true;
            st.val = sliderValue(st, v.getProperty(u.Rect, "bounds"), p.x);
            v.msgSend(void, "setNeedsDisplay:", .{true});
            st.cb(st.ctx, st.val, false);
        },
        .button => {
            st.pressed = true;
            v.msgSend(void, "setNeedsDisplay:", .{true});
        },
    }
}

fn mouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    if (st.kind != .slider or !st.dragging) return;
    const v = u.obj(self);
    const nv = sliderValue(st, v.getProperty(u.Rect, "bounds"), pointOf(self, ev).x);
    if (nv == st.val) return;
    st.val = nv;
    v.msgSend(void, "setNeedsDisplay:", .{true});
    st.cb(st.ctx, st.val, false);
}

fn mouseUp(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    const v = u.obj(self);
    switch (st.kind) {
        .slider => {
            if (!st.dragging) return;
            st.dragging = false;
            v.msgSend(void, "setNeedsDisplay:", .{true});
            st.cb(st.ctx, st.val, true);
        },
        .button => {
            if (!st.pressed) return;
            st.pressed = false;
            v.msgSend(void, "setNeedsDisplay:", .{true});
            const b = v.getProperty(u.Rect, "bounds");
            const p = pointOf(self, ev);
            if (p.x >= 0 and p.x < b.w and p.y >= 0 and p.y < b.h) st.cb(st.ctx, 0, true);
        },
        else => {},
    }
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    const p = pointOf(self, ev);
    const h: i32 = switch (st.kind) {
        .segmented => segAt(st, p.x),
        else => 0,
    };
    if (h != st.hover) {
        st.hover = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    st.hover = -1;
    st.pressed = false;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

// Text field: a borderless NSTextField on a rounded ground

fn fieldDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = wnd.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRound(b, look.radius.control, p.surface_raised, 1);
    draw.strokeRound(b, look.radius.control, p.text, look.alpha.border, look.stroke.hairline);
}

/// A rounded field holding an NSTextField. The text field is returned through `inner` (read its `stringValue`,
/// aim its target and action at the owner).
pub fn field(frame: u.Rect, text: []const u8, placeholder: []const u8, inner: *objc.Object) objc.Object {
    ensure();
    const p = wnd.palette;
    const v = field_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    const tf = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 8, .y = (frame.h - 16) / 2, .w = frame.w - 16, .h = 16 }});
    tf.msgSend(void, "setBordered:", .{false});
    tf.msgSend(void, "setDrawsBackground:", .{false});
    tf.msgSend(void, "setFocusRingType:", .{@as(u64, 1)}); // none
    tf.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{font_size}).value});
    tf.msgSend(void, "setTextColor:", .{draw.col(p.text, 1).value});
    tf.msgSend(void, "setStringValue:", .{u.strn(text).value});
    tf.msgSend(void, "setPlaceholderString:", .{u.strn(placeholder).value});
    tf.getProperty(objc.Object, "cell").msgSend(void, "setSendsActionOnEndEditing:", .{true});
    v.msgSend(void, "addSubview:", .{tf.value});
    inner.* = tf;
    return v;
}
