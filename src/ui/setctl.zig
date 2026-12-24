//! MeowTerm's own controls for the settings window, drawn by hand in the app's look (no NSSwitch, NSSlider or bezel
//! buttons): a switch, a segmented control, a slider, a button, a pop-up, a text field, and a custom control whose owner
//! paints it (radio cards, list rows, disclosure rows). One view class holds the state of every kind, so keyboard focus,
//! the focus ring and VoiceOver work the same everywhere: Tab reaches a control in reading order, Space and Return act,
//! arrows change segments, sliders and radio cards. A control tells its owner through `Callback(ctx, value, final)`: a
//! switch gives 0 or 1, a segmented control or pop-up the index, a slider its value (`final` is false while the thumb is
//! dragged), a button 0, and a radio card 0 for a press or -1 and 1 with `final` false for an arrow key.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const a11y = @import("a11y.zig");
const overlay = @import("overlay.zig");
const L = look.settings;

const gpa = std.heap.c_allocator;

pub const Callback = *const fn (ctx: ?*anyopaque, value: f64, final: bool) void;

pub const Kind = enum { toggle, segmented, slider, button, popup, custom };

/// How a custom control is painted: `r` is its own rectangle, inside the room kept for the focus ring.
pub const State = struct { hot: bool, on: bool, enabled: bool };
pub const Paint = *const fn (ctx: ?*anyopaque, r: u.Rect, s: State) void;
pub const Role = enum { button, radio, row };

/// Controls made and freed so far: a debug counter (`live()`), to see that a rebuilt page gives its controls back.
var made = std.atomic.Value(u32).init(0);
var freed = std.atomic.Value(u32).init(0);

pub fn live() u32 {
    return made.load(.monotonic) -% freed.load(.monotonic);
}

const St = struct {
    kind: Kind,
    /// What VoiceOver reads, and how a rebuilt page finds the control that had the keyboard.
    name: []const u8 = "",
    /// The value VoiceOver reads for a slider (its unit) or a custom control (its whole value).
    note: []const u8 = "",
    labels: []const []const u8 = &.{},
    sel: usize = 0,
    on: bool = false,
    min: f64 = 0,
    max: f64 = 1,
    step: f64 = 1,
    val: f64 = 0,
    btn: draw.ButtonKind = .normal,
    /// A button drawn as accent text only ("Reset", "All themes").
    link: bool = false,
    role: Role = .button,
    radius: f64 = 0,
    paint: ?Paint = null,
    enabled: bool = true,
    hover: i32 = -1,
    pressed: bool = false,
    dragging: bool = false,
    ctx: ?*anyopaque = null,
    cb: Callback,
};

var class: ?objc.Class = null;
var field_class: ?objc.Class = null;
var input_class: ?objc.Class = null;

const font_size = look.font.label;
const thumb_d: f64 = 16;
const track_h: f64 = 4;
pub const switch_w = L.switch_w;
pub const switch_h = L.switch_h;
pub const seg_h = L.control_h;
pub const seg_pad = L.seg_pad;
/// The room around every control for the focus ring: a view cannot draw outside itself.
const ring = look.focus_gap + look.stroke.outline;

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
        .{ "acceptsFirstResponder", acceptsFocus },
        .{ "canBecomeKeyView", canBeKey },
        .{ "becomeFirstResponder", gotFocus },
        .{ "resignFirstResponder", lostFocus },
        .{ "keyDown:", keyDown },
        .{ "isAccessibilityElement", yes },
        .{ "accessibilityRole", axRole },
        .{ "accessibilitySubrole", axSubrole },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityValue", axValue },
        .{ "isAccessibilityEnabled", axEnabled },
        .{ "accessibilityChildren", axChildren },
        .{ "accessibilityPerformPress", axPress },
        .{ "accessibilityPerformIncrement", axMore },
        .{ "accessibilityPerformDecrement", axLess },
        .{ "dealloc", dealloc },
    }, null);
    field_class = u.defineClass("NSView", "MTSetField", null, .{ .{ "isFlipped", yes }, .{ "drawRect:", fieldDraw } }, null);
    input_class = u.defineClass("NSTextField", "MTSetInput", null, .{
        .{ "becomeFirstResponder", inputFocus },
        .{ "textDidEndEditing:", inputEnd },
    }, null);
}

/// The last release of a control frees the state `make` allocated for it and the copies of its texts (`gpa`-owned).
fn dealloc(self: u.Id, _: u.Sel) callconv(.c) void {
    if (menu_of == self) menu_of = null;
    if (stOf(self)) |st| {
        for (st.labels) |l| gpa.free(l);
        if (st.labels.len > 0) gpa.free(st.labels);
        gpa.free(st.name);
        gpa.free(st.note);
        gpa.destroy(st);
        _ = freed.fetchAdd(1, .monotonic);
        u.obj(self).setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    }
    u.obj(self).msgSendSuper(u.cls("NSView"), void, "dealloc", .{});
}

/// Returns the control autoreleased: the caller adds it to a superview, which keeps it. A control that is never added is
/// freed. `frame` is what the eye sees; the view itself is larger by the focus ring's room.
fn make(frame: u.Rect, name: []const u8, st: St) objc.Object {
    ensure();
    const p = gpa.create(St) catch unreachable;
    p.* = st;
    p.name = gpa.dupe(u8, name) catch "";
    p.note = gpa.dupe(u8, st.note) catch "";
    _ = made.fetchAdd(1, .monotonic);
    const v = class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{grown(frame)});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), v.value, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    // The view keeps its own reference to the area; ours (from alloc) ends here.
    area.msgSend(void, "release", .{});
    return v.msgSend(objc.Object, "autorelease", .{});
}

fn grown(r: u.Rect) u.Rect {
    return .{ .x = r.x - ring, .y = r.y - ring, .w = r.w + 2 * ring, .h = r.h + 2 * ring };
}

/// The control's own rectangle inside its view.
fn inner(v: objc.Object) u.Rect {
    const b = v.getProperty(u.Rect, "bounds");
    return .{ .x = ring, .y = ring, .w = b.w - 2 * ring, .h = b.h - 2 * ring };
}

fn copyLabels(labels: []const []const u8) []const []const u8 {
    const copy = gpa.alloc([]const u8, labels.len) catch unreachable;
    for (labels, 0..) |l, i| copy[i] = gpa.dupe(u8, l) catch "";
    return copy;
}

pub fn toggle(frame: u.Rect, name: []const u8, on: bool, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, name, .{ .kind = .toggle, .on = on, .ctx = ctx, .cb = cb, .radius = switch_h / 2 });
}

/// Labels are copied; `sel` is the picked one.
pub fn segmented(frame: u.Rect, name: []const u8, labels: []const []const u8, sel: usize, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, name, .{ .kind = .segmented, .labels = copyLabels(labels), .sel = sel, .ctx = ctx, .cb = cb, .radius = look.popup.ctlR() });
}

/// `unit` is read after the value by VoiceOver.
pub fn slider(frame: u.Rect, name: []const u8, unit: []const u8, min: f64, max: f64, step: f64, value: f64, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, name, .{ .kind = .slider, .note = unit, .min = min, .max = max, .step = step, .val = std.math.clamp(value, min, max), .ctx = ctx, .cb = cb, .radius = 6 });
}

/// `name` is what VoiceOver reads; empty takes the label.
pub fn button(frame: u.Rect, name: []const u8, label: []const u8, kind: draw.ButtonKind, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, if (name.len > 0) name else label, .{ .kind = .button, .labels = copyLabels(&.{label}), .btn = kind, .ctx = ctx, .cb = cb, .radius = look.popup.ctlR() });
}

/// A button that is accent text without a ground.
pub fn link(frame: u.Rect, name: []const u8, label: []const u8, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, if (name.len > 0) name else label, .{ .kind = .button, .link = true, .labels = copyLabels(&.{label}), .ctx = ctx, .cb = cb, .radius = 5 });
}

pub fn popup(frame: u.Rect, name: []const u8, labels: []const []const u8, sel: usize, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, name, .{ .kind = .popup, .labels = copyLabels(labels), .sel = sel, .ctx = ctx, .cb = cb, .radius = look.popup.ctlR() });
}

/// A control its owner paints. `on` is the checked state of a radio card.
pub fn custom(frame: u.Rect, name: []const u8, value: []const u8, role: Role, on: bool, radius: f64, paint: Paint, ctx: ?*anyopaque, cb: Callback) objc.Object {
    return make(frame, name, .{ .kind = .custom, .note = value, .role = role, .on = on, .radius = radius, .paint = paint, .ctx = ctx, .cb = cb });
}

pub fn setEnabled(v: objc.Object, on: bool) void {
    const st = stOf(v.value) orelse return;
    if (st.enabled == on) return;
    st.enabled = on;
    v.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The text field being edited in `ns`, if it is one of ours: the window's field editor names it as its delegate.
fn editedField(ns: objc.Object) ?objc.Object {
    const fr = ns.getProperty(u.Id, "firstResponder");
    if (fr == null or input_class == null) return null;
    if (!u.obj(fr).msgSend(bool, "isKindOfClass:", .{u.cls("NSText").value})) return null;
    const d = u.obj(fr).msgSend(u.Id, "delegate", .{});
    if (d == null or !u.obj(d).msgSend(bool, "isKindOfClass:", .{input_class.?.value})) return null;
    return u.obj(d);
}

/// Whether a field other than `except` is being edited, so its page must not be replaced now.
pub fn editing(ns: objc.Object, except: objc.Object) bool {
    const f = editedField(ns) orelse return false;
    return f.value != except.value;
}

/// The name of the control or field that has the keyboard in `ns`, copied into `buf`; empty when none of ours has it.
pub fn focusedName(ns: objc.Object, buf: []u8) []const u8 {
    if (editedField(ns)) |f| return copyName(u.utf8(f.msgSend(objc.Object, "accessibilityLabel", .{})), buf);
    const fr = ns.getProperty(u.Id, "firstResponder");
    if (fr == null or class == null) return "";
    if (!u.obj(fr).msgSend(bool, "isKindOfClass:", .{class.?.value})) return "";
    return copyName((stOf(fr) orelse return "").name, buf);
}

fn copyName(s: []const u8, buf: []u8) []const u8 {
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    return buf[0..n];
}

/// Gives the keyboard to the control or field called `name` under `root`: a rebuilt page keeps the place of the keyboard.
pub fn focusNamed(ns: objc.Object, root: objc.Object, name: []const u8) bool {
    if (name.len == 0) return false;
    var list: [max_keys]objc.Object = undefined;
    for (keyViews(root, &list)) |v| {
        const own = if (v.msgSend(bool, "isKindOfClass:", .{class.?.value})) (stOf(v.value) orelse continue).name else u.utf8(v.msgSend(objc.Object, "accessibilityLabel", .{}));
        if (std.mem.eql(u8, own, name)) return ns.msgSend(bool, "makeFirstResponder:", .{v.value});
    }
    return false;
}

const max_keys = 400;
var also_key: ?objc.Class = null;

/// A view class of another file that is one stop for Tab, like a control (the grid of themes).
pub fn alsoKeyView(c: objc.Class) void {
    also_key = c;
}

fn isKeyView(v: objc.Object) bool {
    for ([_]?objc.Class{ class, input_class, also_key }) |maybe| if (maybe) |c| if (v.msgSend(bool, "isKindOfClass:", .{c.value})) return true;
    return false;
}

/// Every control and text field under `root`, in reading order: by row from the top, then from the left.
fn keyViews(root: objc.Object, out: *[max_keys]objc.Object) []objc.Object {
    ensure();
    const Walk = struct {
        root: objc.Object,
        list: *[max_keys]objc.Object,
        pos: [max_keys]u.Point = undefined,
        n: usize = 0,
        fn go(w: *@This(), v: objc.Object) void {
            const subs = v.getProperty(objc.Object, "subviews");
            const count = subs.msgSend(u64, "count", .{});
            var i: u64 = 0;
            while (i < count and w.n < max_keys) : (i += 1) {
                const s = subs.msgSend(objc.Object, "objectAtIndex:", .{i});
                if (s.getProperty(bool, "isHidden")) continue;
                if (!isKeyView(s)) {
                    w.go(s);
                    continue;
                }
                const b = s.getProperty(u.Rect, "bounds");
                const r = s.msgSend(u.Rect, "convertRect:toView:", .{ b, w.root.value });
                // Insertion by the middle of the control: a switch and a taller button of one row are one line.
                const at = u.Point{ .x = r.x, .y = r.y + r.h / 2 };
                var k = w.n;
                while (k > 0 and before(at, w.pos[k - 1])) : (k -= 1) {
                    w.pos[k] = w.pos[k - 1];
                    w.list[k] = w.list[k - 1];
                }
                w.pos[k] = at;
                w.list[k] = s;
                w.n += 1;
            }
        }
    };
    var w = Walk{ .root = root, .list = out };
    w.go(root);
    return out[0..w.n];
}

/// Whether a control in the middle of `a` is read before one in `b`.
fn before(a: u.Point, b: u.Point) bool {
    if (@abs(a.y - b.y) > 9) return a.y < b.y;
    return a.x < b.x;
}

/// Links the controls under `root` for Tab and Shift Tab, starting and ending at `first`.
pub fn linkKeys(first: objc.Object, root: objc.Object) void {
    var list: [max_keys]objc.Object = undefined;
    var prev = first;
    for (keyViews(root, &list)) |v| {
        prev.msgSend(void, "setNextKeyView:", .{v.value});
        prev = v;
    }
    prev.msgSend(void, "setNextKeyView:", .{first.value});
}

pub fn lastKeyView(root: objc.Object) ?objc.Object {
    var list: [max_keys]objc.Object = undefined;
    const l = keyViews(root, &list);
    return if (l.len == 0) null else l[l.len - 1];
}

/// Width a segmented control needs for these labels.
pub fn segmentedWidth(labels: []const []const u8) f64 {
    var w: f64 = 2;
    for (labels) |l| w += segW(l) + 2;
    return w;
}

/// The width of a button with this label.
pub fn buttonWidth(label: []const u8) f64 {
    return @ceil(draw.textWidth(label, font_size, .semibold)) + 2 * L.button_pad;
}

pub fn linkWidth(label: []const u8) f64 {
    return @ceil(draw.textWidth(label, font_size, .regular)) + 4;
}

fn segW(l: []const u8) f64 {
    return @ceil(draw.textWidth(l, font_size, .semibold)) + seg_pad * 2;
}

const snap = @import("../model/settings.zig").snap;

// Keyboard

/// A click never moves the keyboard here, as with the system's own buttons: only Tab and VoiceOver do.
fn acceptsFocus(self: u.Id, _: u.Sel) callconv(.c) bool {
    const st = stOf(self) orelse return false;
    if (!st.enabled) return false;
    const ev = u.app().getProperty(u.Id, "currentEvent");
    return ev == null or u.obj(ev).getProperty(u64, "type") != 1;
}

fn canBeKey(self: u.Id, _: u.Sel) callconv(.c) bool {
    const st = stOf(self) orelse return false;
    return st.enabled and !u.obj(self).msgSend(bool, "isHiddenOrHasHiddenAncestor", .{});
}

fn redraw(self: u.Id) void {
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn gotFocus(self: u.Id, _: u.Sel) callconv(.c) bool {
    redraw(self);
    // Tab past the edge of the page scrolls it, with a little room around the control.
    const v = u.obj(self);
    const b = v.getProperty(u.Rect, "bounds");
    _ = v.msgSend(bool, "scrollRectToVisible:", .{u.Rect{ .x = b.x, .y = b.y - 24, .w = b.w, .h = b.h + 48 }});
    return true;
}

fn lostFocus(self: u.Id, _: u.Sel) callconv(.c) bool {
    redraw(self);
    return true;
}

fn hasFocus(v: objc.Object) bool {
    const w = v.getProperty(u.Id, "window");
    if (w == null) return false;
    return u.obj(w).getProperty(u.Id, "firstResponder") == v.value;
}

/// What Space, Return and VoiceOver's press do.
fn act(self: u.Id, st: *St) void {
    if (!st.enabled) return;
    switch (st.kind) {
        .toggle => {
            st.on = !st.on;
            redraw(self);
            st.cb(st.ctx, if (st.on) 1 else 0, true);
        },
        .popup => openPopup(self, st),
        .button, .custom => st.cb(st.ctx, 0, true),
        .segmented => setSeg(self, st, (st.sel + 1) % st.labels.len),
        .slider => {},
    }
}

fn setSeg(self: u.Id, st: *St, i: usize) void {
    if (i == st.sel or i >= st.labels.len) return;
    st.sel = i;
    redraw(self);
    st.cb(st.ctx, @floatFromInt(i), true);
}

/// An arrow key or VoiceOver's increment: one segment, one slider step, or the next radio card.
fn stepBy(self: u.Id, st: *St, dir: f64) void {
    if (!st.enabled) return;
    switch (st.kind) {
        .segmented => if (dir > 0) setSeg(self, st, @min(st.sel + 1, st.labels.len - 1)) else if (st.sel > 0) setSeg(self, st, st.sel - 1),
        .slider => {
            const v = snap(st.val + dir * st.step, st.min, st.max, st.step);
            if (v == st.val) return;
            st.val = v;
            redraw(self);
            st.cb(st.ctx, v, true);
        },
        .custom => if (st.role == .radio) st.cb(st.ctx, dir, false),
        else => {},
    }
}

/// Tab and Shift Tab from a view of our own; false for any other key.
pub fn tabKey(self: u.Id, ev: u.Id) bool {
    const e = u.obj(ev);
    const win = u.obj(self).getProperty(u.Id, "window");
    if (win == null or e.getProperty(u16, "keyCode") != 48) return false;
    if (e.getProperty(u64, "modifierFlags") & (1 << 17) != 0) u.obj(win).msgSend(void, "selectKeyViewPrecedingView:", .{self}) else u.obj(win).msgSend(void, "selectKeyViewFollowingView:", .{self});
    return true;
}

fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    if (tabKey(self, ev)) return;
    const e = u.obj(ev);
    const v = u.obj(self);
    switch (e.getProperty(u16, "keyCode")) {
        36, 49, 76 => act(self, st),
        123 => stepBy(self, st, -1),
        124 => stepBy(self, st, 1),
        // Up is more on a slider and back in a row of choices.
        126 => if (st.kind == .popup) openPopup(self, st) else stepBy(self, st, if (st.kind == .slider) 1 else -1),
        125 => if (st.kind == .popup) openPopup(self, st) else stepBy(self, st, if (st.kind == .slider) -1 else 1),
        else => v.msgSendSuper(u.cls("NSView"), void, "keyDown:", .{ev}),
    }
}

/// The control whose list is open; null when a rebuilt page took it away first.
var menu_of: u.Id = null;

fn openPopup(self: u.Id, st: *St) void {
    const v = u.obj(self);
    const win = v.getProperty(u.Id, "window");
    if (win == null) return;
    const items = gpa.alloc(overlay.Item, st.labels.len) catch return;
    defer gpa.free(items);
    for (st.labels, items, 0..) |l, *it, i| it.* = .{ .title = l, .tag = @intCast(i), .checked = i == st.sel };
    menu_of = self;
    overlay.showMenuBelow(u.obj(win), v, inner(v), true, items, null, popupPicked);
}

fn popupPicked(_: ?*anyopaque, tag: i64) void {
    const self = menu_of;
    if (self == null) return;
    const st = stOf(self) orelse return;
    st.sel = @intCast(tag);
    redraw(self);
    st.cb(st.ctx, @floatFromInt(tag), true);
}

// VoiceOver

fn axRole(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const st = stOf(self) orelse return null;
    return u.str(switch (st.kind) {
        .toggle => a11y.roles.checkbox,
        .segmented => "AXRadioGroup",
        .slider => "AXSlider",
        .popup => "AXPopUpButton",
        .button => a11y.roles.button,
        .custom => if (st.role == .radio) a11y.roles.radio else a11y.roles.button,
    }).value;
}

fn axSubrole(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const st = stOf(self) orelse return null;
    return if (st.kind == .toggle) u.str("AXSwitch").value else null;
}

fn axLabel(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const st = stOf(self) orelse return null;
    return u.strn(st.name).value;
}

fn axValue(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const st = stOf(self) orelse return null;
    var b: [64]u8 = undefined;
    switch (st.kind) {
        .toggle => return u.cls("NSNumber").msgSend(u.Id, "numberWithBool:", .{st.on}),
        .segmented, .popup => return if (st.sel < st.labels.len) u.strn(st.labels[st.sel]).value else null,
        .slider => return u.strn(std.fmt.bufPrint(&b, "{d}{s}", .{ @as(i64, @intFromFloat(st.val)), st.note }) catch "").value,
        .button => return null,
        .custom => return if (st.role == .radio) u.cls("NSNumber").msgSend(u.Id, "numberWithBool:", .{st.on}) else u.strn(st.note).value,
    }
}

fn axEnabled(self: u.Id, _: u.Sel) callconv(.c) bool {
    const st = stOf(self) orelse return false;
    return st.enabled;
}

/// The segments of a segmented control, so VoiceOver can press one by name.
fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const st = stOf(self) orelse return null;
    if (st.kind != .segmented) return null;
    a11y.registerPress("setseg:", axSegPress);
    var specs: [8]a11y.Spec = undefined;
    var ids: [8][40]u8 = undefined;
    const n = @min(st.labels.len, specs.len);
    const b = inner(u.obj(self));
    var x: f64 = b.x + 2;
    for (st.labels[0..n], 0..) |l, i| {
        const w = segW(l);
        specs[i] = .{ .role = a11y.roles.radio, .label = l, .rect = .{ .x = x, .y = b.y, .w = w, .h = b.h }, .selected = i == st.sel, .enabled = st.enabled, .value = if (i == st.sel) "1" else "0", .ident = std.fmt.bufPrint(&ids[i], "setseg:{d}:{d}", .{ @intFromPtr(self), i }) catch "" };
        x += w + 2;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

/// `rest` is the control and the segment. The control is looked up among the live ones of the settings window first, so
/// an element kept by VoiceOver after a rebuild does nothing.
fn axSegPress(rest: []const u8) void {
    const colon = std.mem.indexOfScalar(u8, rest, ':') orelse return;
    const addr = std.fmt.parseInt(usize, rest[0..colon], 10) catch return;
    const i = std.fmt.parseInt(usize, rest[colon + 1 ..], 10) catch return;
    const ns = @import("settings.zig").windowObj() orelse return;
    var list: [max_keys]objc.Object = undefined;
    for (keyViews(ns.getProperty(objc.Object, "contentView"), &list)) |v| if (@intFromPtr(v.value) == addr) {
        const st = stOf(v.value) orelse return;
        if (st.kind == .segmented and st.enabled) setSeg(v.value, st, i);
        return;
    };
}

fn axPress(self: u.Id, _: u.Sel) callconv(.c) bool {
    const st = stOf(self) orelse return false;
    if (!st.enabled or st.kind == .slider) return false;
    act(self, st);
    return true;
}

fn axMore(self: u.Id, _: u.Sel) callconv(.c) bool {
    stepBy(self, stOf(self) orelse return false, 1);
    return true;
}

fn axLess(self: u.Id, _: u.Sel) callconv(.c) bool {
    stepBy(self, stOf(self) orelse return false, -1);
    return true;
}

// Drawing

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const st = stOf(self) orelse return;
    const v = u.obj(self);
    const b = inner(v);
    const p = wnd.palette;
    const dim: f64 = if (st.enabled) 1 else look.alpha.disabled;
    const cy = b.y + b.h / 2;
    switch (st.kind) {
        .toggle => {
            const r = u.Rect{ .x = b.x + b.w - switch_w, .y = cy - switch_h / 2, .w = switch_w, .h = switch_h };
            if (st.on) draw.fillRound(r, switch_h / 2, p.accent, dim) else draw.fillRound(r, switch_h / 2, p.tertiary, 0.45 * dim);
            if (look.contrast) draw.strokeRound(r, switch_h / 2, p.text, look.popup.edge(), look.stroke.hairline);
            const d = switch_h - 4;
            const kx = if (st.on) r.x + r.w - 2 - d / 2 else r.x + 2 + d / 2;
            draw.fillDot(kx, cy, d, .{ .r = 1, .g = 1, .b = 1 });
        },
        .segmented => {
            draw.fillRound(b, st.radius, p.surface_hover, dim);
            var x: f64 = b.x + 2;
            for (st.labels, 0..) |l, i| {
                const w = segW(l);
                const seg = u.Rect{ .x = x, .y = b.y + 2, .w = w, .h = b.h - 4 };
                const on = i == st.sel;
                const hot = st.hover == @as(i32, @intCast(i)) and st.enabled;
                if (on) {
                    draw.fillRound(seg, st.radius - 2, p.background, dim);
                    draw.strokeRound(seg, st.radius - 2, p.text, look.popup.edge(), look.stroke.hairline);
                }
                const face: draw.Face = if (on) .semibold else .regular;
                const c = if (!st.enabled) p.tertiary else if (on or hot) p.text else p.secondary;
                const tw = draw.textWidth(l, font_size, face);
                draw.textMid(l, x + (w - tw) / 2, cy, tw + 4, font_size, c, face);
                x += w + 2;
            }
        },
        .slider => {
            const half = thumb_d / 2;
            const frac = if (st.max > st.min) (st.val - st.min) / (st.max - st.min) else 0;
            const x = b.x + half + frac * (b.w - thumb_d);
            draw.fillRound(.{ .x = b.x + half, .y = cy - track_h / 2, .w = b.w - thumb_d, .h = track_h }, track_h / 2, p.tertiary, 0.45 * dim);
            draw.fillRound(.{ .x = b.x + half, .y = cy - track_h / 2, .w = x - b.x - half, .h = track_h }, track_h / 2, p.accent, dim);
            draw.fillDot(x, cy, thumb_d, .{ .r = 1, .g = 1, .b = 1 });
            draw.strokeDot(x, cy, thumb_d, p.text, 0.2, look.stroke.hairline);
            if (st.dragging) draw.strokeDot(x, cy, thumb_d, p.accent, 0.9, 2);
        },
        .button => {
            const label = st.labels[0];
            if (st.link) {
                const c = if (!st.enabled) p.tertiary else p.accent;
                draw.textMid(label, b.x + 2, cy, b.w, font_size, c, .regular);
                // A line under the word says it is a link without its colour.
                if (st.hover == 0 and st.enabled) draw.fillRect(.{ .x = b.x + 2, .y = cy + 8, .w = draw.textWidth(label, font_size, .regular), .h = look.stroke.hairline }, c, 0.7);
            } else if (!st.enabled) {
                draw.fillRound(b, st.radius, p.surface, 0.5);
                draw.strokeRound(b, st.radius, p.text, look.alpha.border * 0.5, look.stroke.hairline);
                const tw = @min(draw.textWidth(label, font_size, .medium), b.w);
                draw.textMid(label, b.x + (b.w - tw) / 2, cy, tw + 4, font_size, p.tertiary, .medium);
            } else draw.button(b, label, font_size, st.radius, st.btn, st.hover == 0 or st.pressed, p);
        },
        .popup => {
            draw.fillRound(b, st.radius, if (st.hover == 0) p.surface_hover else p.surface_raised, dim);
            draw.strokeRound(b, st.radius, p.text, look.popup.edge(), look.stroke.hairline);
            const label = if (st.sel < st.labels.len) st.labels[st.sel] else "";
            draw.textMid(label, b.x + 10, cy, b.w - 34, font_size, if (st.enabled) p.text else p.tertiary, .regular);
            draw.symbolAt("chevron.up.chevron.down", b.x + b.w - 14, cy, 10, look.weight.medium, p.secondary, dim);
        },
        .custom => if (st.paint) |f| f(st.ctx, b, .{ .hot = st.enabled and (st.hover == 0 or st.pressed), .on = st.on, .enabled = st.enabled }),
    }
    if (hasFocus(v)) draw.focusRing(if (st.kind == .toggle) u.Rect{ .x = b.x + b.w - switch_w, .y = cy - switch_h / 2, .w = switch_w, .h = switch_h } else b, st.radius, p);
}

// Mouse

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn segAt(st: *const St, x: f64) i32 {
    var sx: f64 = ring + 2;
    for (st.labels, 0..) |l, i| {
        const w = segW(l) + 2;
        if (x >= sx and x < sx + w) return @intCast(i);
        sx += w;
    }
    return -1;
}

fn sliderValue(st: *const St, b: u.Rect, x: f64) f64 {
    const half = thumb_d / 2;
    const frac = std.math.clamp((x - b.x - half) / @max(b.w - thumb_d, 1), 0, 1);
    return snap(st.min + frac * (st.max - st.min), st.min, st.max, st.step);
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    if (!st.enabled) return;
    const p = pointOf(self, ev);
    switch (st.kind) {
        .toggle, .popup => act(self, st),
        .segmented => {
            const i = segAt(st, p.x);
            if (i >= 0) setSeg(self, st, @intCast(i));
        },
        .slider => {
            st.dragging = true;
            st.val = sliderValue(st, inner(u.obj(self)), p.x);
            redraw(self);
            st.cb(st.ctx, st.val, false);
        },
        .button, .custom => {
            st.pressed = true;
            redraw(self);
        },
    }
}

fn mouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    if (st.kind != .slider or !st.dragging) return;
    const nv = sliderValue(st, inner(u.obj(self)), pointOf(self, ev).x);
    if (nv == st.val) return;
    st.val = nv;
    redraw(self);
    st.cb(st.ctx, st.val, false);
}

fn mouseUp(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    switch (st.kind) {
        .slider => {
            if (!st.dragging) return;
            st.dragging = false;
            redraw(self);
            st.cb(st.ctx, st.val, true);
        },
        .button, .custom => {
            if (!st.pressed) return;
            st.pressed = false;
            redraw(self);
            const b = u.obj(self).getProperty(u.Rect, "bounds");
            const p = pointOf(self, ev);
            if (p.x >= 0 and p.x < b.w and p.y >= 0 and p.y < b.h) st.cb(st.ctx, 0, true);
        },
        else => {},
    }
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    const h: i32 = if (st.kind == .segmented) segAt(st, pointOf(self, ev).x) else 0;
    if (h != st.hover) {
        st.hover = h;
        redraw(self);
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const st = stOf(self) orelse return;
    st.hover = -1;
    st.pressed = false;
    redraw(self);
}

// Text field: a borderless NSTextField on a rounded ground, with an accent edge while it is edited

fn fieldDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = wnd.palette;
    const v = u.obj(self);
    const b = v.getProperty(u.Rect, "bounds");
    draw.fillRound(b, look.popup.ctlR(), p.background, 1);
    const tf = v.getProperty(objc.Object, "subviews").msgSend(u.Id, "firstObject", .{});
    const typing = tf != null and u.obj(tf).msgSend(u.Id, "currentEditor", .{}) != null;
    if (typing) draw.strokeRound(b, look.popup.ctlR(), p.accent, 1, look.stroke.outline) else draw.strokeRound(b, look.popup.ctlR(), p.text, look.popup.edge(), look.stroke.hairline);
}

fn inputRedraw(self: u.Id) void {
    const s = u.obj(self).getProperty(u.Id, "superview");
    if (s != null) redraw(s);
}

fn inputFocus(self: u.Id, _: u.Sel) callconv(.c) bool {
    const ok = u.obj(self).msgSendSuper(u.cls("NSTextField"), bool, "becomeFirstResponder", .{});
    inputRedraw(self);
    if (ok) _ = u.obj(self).msgSend(bool, "scrollRectToVisible:", .{u.obj(self).getProperty(u.Rect, "bounds")});
    return ok;
}

fn inputEnd(self: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    u.obj(self).msgSendSuper(u.cls("NSTextField"), void, "textDidEndEditing:", .{note});
    inputRedraw(self);
}

/// A rounded field holding an NSTextField. The text field is returned through `out` (read its `stringValue`,
/// aim its target and action at the owner).
pub fn field(frame: u.Rect, name: []const u8, text: []const u8, placeholder: []const u8, out: *objc.Object) objc.Object {
    ensure();
    const p = wnd.palette;
    const v = field_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame}).msgSend(objc.Object, "autorelease", .{});
    const tf = input_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 8, .y = (frame.h - 16) / 2, .w = frame.w - 16, .h = 16 }}).msgSend(objc.Object, "autorelease", .{});
    tf.msgSend(void, "setBordered:", .{false});
    tf.msgSend(void, "setDrawsBackground:", .{false});
    tf.msgSend(void, "setFocusRingType:", .{@as(u64, 1)}); // none
    tf.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{font_size}).value});
    tf.msgSend(void, "setTextColor:", .{draw.col(p.text, 1).value});
    tf.msgSend(void, "setStringValue:", .{u.strn(text).value});
    tf.msgSend(void, "setPlaceholderString:", .{u.strn(placeholder).value});
    tf.msgSend(void, "setAccessibilityLabel:", .{u.strn(name).value});
    const cell = tf.getProperty(objc.Object, "cell");
    cell.msgSend(void, "setSendsActionOnEndEditing:", .{true});
    cell.msgSend(void, "setScrollable:", .{true});
    v.msgSend(void, "addSubview:", .{tf.value});
    out.* = tf;
    return v;
}

test "controls are read by row, then from the left" {
    const at = struct {
        fn p(x: f64, y: f64) u.Point {
            return .{ .x = x, .y = y };
        }
    }.p;
    try std.testing.expect(before(at(400, 20), at(10, 60)));
    try std.testing.expect(before(at(10, 24), at(400, 20)));
    try std.testing.expect(!before(at(400, 20), at(10, 24)));
}
