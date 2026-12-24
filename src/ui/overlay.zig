//! The overlay kit: MeowTerm's own tooltip, context menu, confirm and alert dialog, popover, modal and popup button.
//! Everything is drawn inside the window with the look.zig tokens: one ground, a hairline border, radius 10 and one shadow.
//! No NSAlert, NSMenu, NSPopover or system tooltip is used. Geometry and hit testing are pure and tested in
//! overlay_layout.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const lay = @import("overlay_layout.zig");
const theme = @import("theme.zig");
const a11y = @import("a11y.zig");
const confirm_flag = @import("confirm.zig");
const a11y_text = @import("a11y_text.zig");
const wnd = @import("window.zig");
const gpa = std.heap.c_allocator;

pub const cancelled = std.math.maxInt(usize);

fn pal() theme.Palette {
    return wnd.palette;
}

// Host: one transparent container over each window's content

pub const Host = struct {
    ns: objc.Object,
    view: objc.Object,
    menu: ?*Menu = null,
    dialog: ?*Dialog = null,
    pop: ?*Pop = null,
    tip: ?objc.Object = null,
    tip_gen: u64 = 0,
    tip_text: [640]u8 = undefined,
    tip_len: usize = 0,
    tip_shown: bool = false,
    pointer: u.Point = .{ .x = 0, .y = 0 },
    /// The hover card (usage, resources): a dark bubble with a pointer, drawn by `card_ops`. Not blocking.
    card: ?objc.Object = null,
    card_ops: ?*const CardOps = null,
    card_gen: u64 = 0,
    card_body: u.Rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    card_arrow_x: f64 = 0,
    card_arrow_up: bool = false,

    fn blocking(self: *const Host) bool {
        return self.menu != null or self.dialog != null or self.pop != null;
    }
};

var hosts: std.ArrayList(*Host) = .empty;
var host_class: ?objc.Class = null;
var scrim_class: ?objc.Class = null;
var tip_class: ?objc.Class = null;
var card_class: ?objc.Class = null;
var menu_class: ?objc.Class = null;
var dialog_class: ?objc.Class = null;
var chrome_class: ?objc.Class = null;
var popbtn_class: ?objc.Class = null;
var tracker_class: ?objc.Class = null;
var dlg_delegate: ?objc.Object = null;

fn flipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn nilHit(_: u.Id, _: u.Sel, _: u.Point) callconv(.c) u.Id {
    return null;
}

fn pointerOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn hostOf(self: u.Id) ?*Host {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

/// The host's own hit test: nothing is hit while only a tooltip shows, so clicks reach the app below.
fn hostHit(self: u.Id, _: u.Sel, p: u.Point) callconv(.c) u.Id {
    const h = hostOf(self) orelse return null;
    const v = u.obj(self);
    if (!h.blocking()) {
        // Only a hover card takes the pointer; everything else falls through to the app below.
        const c = h.card orelse return null;
        const local = v.msgSend(u.Point, "convertPoint:fromView:", .{ p, v.getProperty(u.Id, "superview") });
        return c.msgSend(u.Id, "hitTest:", .{local});
    }
    const local = v.msgSend(u.Point, "convertPoint:fromView:", .{ p, v.getProperty(u.Id, "superview") });
    const subs = v.getProperty(objc.Object, "subviews");
    var i = subs.msgSend(u64, "count", .{});
    while (i > 0) {
        i -= 1;
        const s = subs.msgSend(u.Id, "objectAtIndex:", .{i});
        const hit = u.obj(s).msgSend(u.Id, "hitTest:", .{local});
        if (hit != null) return hit;
    }
    return null;
}

fn ensureClasses() void {
    if (host_class != null) return;
    a11y.registerPress("menu:", menuAxPress);
    a11y.registerPress("dlg:", dialogAxPress);
    host_class = u.defineClass("NSView", "MTOvHost", "mt_ptr", .{ .{ "isFlipped", flipped }, .{ "hitTest:", hostHit } }, null);
    scrim_class = u.defineClass("NSView", "MTOvScrim", "mt_ptr", .{
        .{ "isFlipped", flipped },
        .{ "drawRect:", scrimDraw },
        .{ "mouseDown:", scrimDown },
        .{ "rightMouseDown:", scrimDown },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    tip_class = u.defineClass("NSView", "MTOvTip", "mt_ptr", .{ .{ "isFlipped", flipped }, .{ "drawRect:", tipDraw }, .{ "hitTest:", nilHit } }, null);
    card_class = u.defineClass("NSView", "MTOvCard", "mt_ptr", .{
        .{ "isFlipped", flipped },
        .{ "drawRect:", cardDraw },
        .{ "mouseDown:", cardDown },
        .{ "mouseEntered:", cardEntered },
        .{ "mouseExited:", cardExited },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    menu_class = u.defineClass("NSView", "MTOvMenu", "mt_ptr", .{
        .{ "isFlipped", flipped },
        .{ "drawRect:", menuDraw },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleMenu },
        .{ "accessibilityChildren", menuAxChildren },
        .{ "mouseDown:", menuDown },
        .{ "mouseMoved:", menuMoved },
        .{ "scrollWheel:", menuScroll },
        .{ "keyDown:", menuKey },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    dialog_class = u.defineClass("NSView", "MTOvDialog", "mt_ptr", .{
        .{ "isFlipped", flipped },
        .{ "drawRect:", dialogDraw },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", dialogAxLabel },
        .{ "accessibilityChildren", dialogAxChildren },
        .{ "mouseDown:", dialogDown },
        .{ "mouseMoved:", dialogMoved },
        .{ "scrollWheel:", dialogScroll },
        .{ "keyDown:", dialogKey },
        .{ "acceptsFirstResponder", yes },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    chrome_class = u.defineClass("NSView", "MTOvChrome", "mt_ptr", .{ .{ "isFlipped", flipped }, .{ "drawRect:", chromeDraw } }, null);
    popbtn_class = u.defineClass("NSView", "MTOvPopupButton", "mt_ptr", .{
        .{ "isFlipped", flipped },
        .{ "drawRect:", popbtnDraw },
        .{ "mouseDown:", popbtnDown },
        .{ "mouseEntered:", popbtnEnter },
        .{ "mouseExited:", popbtnExit },
        .{ "acceptsFirstMouse:", yesArg },
    }, null);
    tracker_class = u.defineClass("NSObject", "MTOvTracker", "mt_ptr", .{
        .{ "mouseMoved:", trackMoved },
        .{ "mouseEntered:", trackMoved },
        .{ "mouseExited:", trackExited },
    }, null);
    dlg_delegate = u.defineClass("NSObject", "MTOvDialogDelegate", "mt_ptr", .{
        .{ "control:textView:doCommandBySelector:", dialogCommand },
        .{ "controlTextDidChange:", dialogTyped },
    }, null).msgSend(objc.Object, "new", .{});
}

/// The host of a window, made on first use. Null when the window has no content view yet.
pub fn hostFor(ns: objc.Object) ?*Host {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        raise(h);
        return h;
    };
    ensureClasses();
    const cv = ns.getProperty(u.Id, "contentView");
    if (cv == null) return null;
    const b = u.obj(cv).getProperty(u.Rect, "bounds");
    const view = host_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{b});
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    const h = gpa.create(Host) catch return null;
    h.* = .{ .ns = ns, .view = view };
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(h))));
    u.obj(cv).msgSend(void, "addSubview:", .{view.value});
    hosts.append(gpa, h) catch {};
    return h;
}

/// Puts the window's overlay layer in front again. Settings builds and swaps pages after the layer was made, and a menu,
/// a tip, a dialog or a popover that was already open would then be drawn behind the page: call this after adding views.
pub fn raiseHost(ns: objc.Object) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) raise(h);
}

/// Keeps the host above every sibling in the content view. The host is added once, but pages, tab views and panels
/// are added to the same content view later (Settings builds its pages on demand), and a layer that lives in the host
/// would then sit behind them. Cheap when the host is already last.
fn raise(h: *Host) void {
    const sup = h.view.getProperty(u.Id, "superview");
    if (sup == null) return;
    const last = u.obj(sup).getProperty(objc.Object, "subviews").msgSend(objc.Object, "lastObject", .{});
    if (last.value == h.view.value) return;
    // NSWindowAbove (1) relative to nil: to the front of the siblings.
    u.obj(sup).msgSend(void, "addSubview:positioned:relativeTo:", .{ h.view.value, @as(i64, 1), @as(?*anyopaque, null) });
}

/// A window is closing: its host goes with it.
pub fn forget(ns: objc.Object) void {
    for (hosts.items, 0..) |h, i| if (h.ns.value == ns.value) {
        if (h.menu) |m| destroyMenu(m, false);
        if (h.dialog) |d| destroyDialog(d);
        // The callback runs (it frees the content's +1 and the caller's state), but focus is not moved: the window is going.
        if (h.pop) |p| destroyPop(p, false);
        h.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        _ = hosts.swapRemove(i);
        gpa.destroy(h);
        return;
    };
}

/// The host's bounds (the window's content area, top left origin).
pub fn hostBounds(h: *Host) lay.Rect {
    const b = h.view.getProperty(u.Rect, "bounds");
    return .{ .x = 0, .y = 0, .w = b.w, .h = b.h };
}

/// A point of `view` in host coordinates.
pub fn toHost(h: *Host, view: objc.Object, p: u.Point) u.Point {
    return h.view.msgSend(u.Point, "convertPoint:fromView:", .{ p, view.value });
}

pub fn rectToHost(h: *Host, view: objc.Object, r: u.Rect) u.Rect {
    return h.view.msgSend(u.Rect, "convertRect:fromView:", .{ r, view.value });
}

pub fn isBlocking(ns: objc.Object) bool {
    for (hosts.items) |h| if (h.ns.value == ns.value) return h.blocking();
    return false;
}

/// Seconds: a menu, a popover, a tooltip and a card come in 100 ms and go in 80; a dialog and its scrim take 150.
const quick_in = 0.10;
const quick_out = 0.08;
const slow = 0.15;

fn fadeIn(v: objc.Object, secs: f64) void {
    if (reduceMotion()) return;
    v.msgSend(void, "setAlphaValue:", .{@as(f64, 0)});
    const ctx = u.cls("NSAnimationContext");
    ctx.msgSend(void, "beginGrouping", .{});
    ctx.msgSend(objc.Object, "currentContext", .{}).msgSend(void, "setDuration:", .{secs});
    v.msgSend(objc.Object, "animator", .{}).msgSend(void, "setAlphaValue:", .{@as(f64, 1)});
    ctx.msgSend(void, "endGrouping", .{});
}

/// Overlays fade out as well as in. The view is kept for the fade and removed afterwards; its owner has already cleared
/// `mt_ptr`, so nothing draws or reacts meanwhile.
/// Under Reduce Motion the view goes at once.
/// Takes over the caller's +1 (every caller holds the `alloc` reference of the view and drops its pointer): the fade
/// path releases it in `fadeDone`, the Reduce Motion path autoreleases it, because the caller can be an event handler of
/// the view itself (a click on a menu row, Escape in a popover).
pub fn fadeOutRemove(v: objc.Object) void {
    fadeOut(v, reduceMotion(), quick_out);
}

/// `reduce` is decided by the caller when it must act on the same answer (`freeScrim`).
fn fadeOut(v: objc.Object, reduce: bool, secs: f64) void {
    if (reduce) {
        v.msgSend(void, "removeFromSuperview", .{});
        return v.msgSend(void, "autorelease", .{});
    }
    const ctx = u.cls("NSAnimationContext");
    ctx.msgSend(void, "beginGrouping", .{});
    ctx.msgSend(objc.Object, "currentContext", .{}).msgSend(void, "setDuration:", .{secs});
    v.msgSend(objc.Object, "animator", .{}).msgSend(void, "setAlphaValue:", .{@as(f64, 0)});
    ctx.msgSend(void, "endGrouping", .{});
    u.onMainAfter(@intFromFloat(secs * 1000 + 20), v.value, fadeDone);
}

fn fadeDone(c: ?*anyopaque) callconv(.c) void {
    const v = u.obj(@ptrCast(@alignCast(c.?)));
    v.msgSend(void, "removeFromSuperview", .{});
    v.msgSend(void, "release", .{});
}

/// System Reduce Motion (Accessibility): fades and row motion are skipped.
pub fn reduceMotion() bool {
    return u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "accessibilityDisplayShouldReduceMotion", .{});
}

/// The one shadow of every popup (look.popup).
pub fn floatShadow(v: objc.Object) void {
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setMasksToBounds:", .{false});
    layer.msgSend(void, "setShadowOpacity:", .{look.popup.shadowOpacity(pal().is_light)});
    layer.msgSend(void, "setShadowRadius:", .{look.popup.shadowRadius()});
    layer.msgSend(void, "setShadowOffset:", .{u.Size{ .w = 0, .h = -look.popup.shadowDy() }});
    layer.msgSend(void, "setShadowColor:", .{u.nsColor(0, 0, 0, 1).getProperty(?*anyopaque, "CGColor")});
}

pub fn panelBackground(r: u.Rect, radius: f64) void {
    const p = pal();
    draw.fillRound(r, radius, ground(p), 1);
    draw.strokeRound(r, radius, p.text, look.popup.edge(), look.stroke.hairline);
}

/// The ground of every popup: the raised surface on a dark theme, the page itself on a light one, where the shadow lifts it.
pub fn ground(p: theme.Palette) theme.Color {
    return if (p.is_light) p.background else p.surface_raised;
}

/// The view keeps its own reference to the area it is given, so a caller that never takes the area off again uses this.
fn addTracking(v: objc.Object, owner: u.Id) void {
    const area = newTracking(v, owner);
    area.msgSend(void, "release", .{});
}

/// Adds the area and returns it with the +1 of its `alloc`: the caller releases it (`unregisterTooltip` does).
fn newTracking(v: objc.Object, owner: u.Id) objc.Object {
    // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), owner, @as(?*anyopaque, null) });
    v.msgSend(void, "addTrackingArea:", .{area.value});
    return area;
}

fn focusBack(h: *Host) void {
    // A panel or dialog still open takes the keyboard back from the menu or dialog that was over it.
    if (h.dialog) |d| {
        _ = h.ns.msgSend(bool, "makeFirstResponder:", .{(d.field orelse d.view).value});
    } else if (h.pop) |p| {
        _ = h.ns.msgSend(bool, "makeFirstResponder:", .{p.content.value});
    } else wnd.focusFor(h.ns.value);
}

// Scrim: catches the click outside an open layer

const ScrimInfo = struct { host: *Host, kind: enum { menu, dialog, pop }, dim: f64, dead: bool = false };

fn makeScrim(h: *Host, kind: @FieldType(ScrimInfo, "kind"), dim: f64) objc.Object {
    const info = gpa.create(ScrimInfo) catch unreachable;
    info.* = .{ .host = h, .kind = kind, .dim = dim };
    const v = scrim_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{h.view.getProperty(u.Rect, "bounds")});
    v.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(info))));
    h.view.msgSend(void, "addSubview:", .{v.value});
    if (dim > 0) fadeIn(v, slow);
    return v;
}

fn scrimInfo(self: u.Id) ?*ScrimInfo {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn freeScrim(v: objc.Object) void {
    const info = scrimInfo(v.value);
    // One reading of Reduce Motion decides both the view's path and the info's: the fade keeps the info 200 ms.
    const reduce = reduceMotion();
    // A dim scrim fades out with its panel and keeps its info (it draws from it) until it is gone.
    if (info) |i| if (i.dim > 0 and !reduce) {
        i.dead = true;
        fadeOut(v, false, slow);
        u.onMainAfter(200, i, freeInfo);
        return;
    };
    if (info) |i| gpa.destroy(i);
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    v.msgSend(void, "removeFromSuperview", .{});
    // Autorelease: a click on the scrim calls this from the scrim's own mouseDown:.
    v.msgSend(void, "autorelease", .{});
}

fn freeInfo(c: ?*anyopaque) callconv(.c) void {
    gpa.destroy(@as(*ScrimInfo, @ptrCast(@alignCast(c.?))));
}

fn scrimDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const i = scrimInfo(self) orelse return;
    if (i.dim <= 0) return;
    draw.fillRect(u.obj(self).getProperty(u.Rect, "bounds"), .{ .r = 0, .g = 0, .b = 0 }, i.dim);
}

/// A click outside a menu or a panel without a dim closes it and goes on to what is under it, as in
/// the reference design (`OptionsMenu.handle` returns the event). A dialog or a dimmed panel swallows it.
fn scrimDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const i = scrimInfo(self) orelse return;
    if (i.dead) return;
    const win = u.obj(self).getProperty(u.Id, "window");
    var pass = false;
    // A click on the control that opened the list only closes it: passed on, it would open it again.
    const opener: ?lay.Rect = switch (i.kind) {
        .menu => if (i.host.menu) |m| m.opener else null,
        .pop => if (i.host.pop) |p| p.opener else null,
        .dialog => null,
    };
    const at = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    switch (i.kind) {
        .menu => {
            closeMenu(i.host);
            pass = true;
        },
        .dialog => finishDialog(i.host, cancelled),
        .pop => {
            pass = i.dim <= 0;
            closePop(i.host);
        },
    }
    if (!pass or win == null) return;
    if (opener) |o| if (at.x >= o.x and at.x < o.x + o.w and at.y >= o.y and at.y < o.y + o.h) return;
    u.obj(win).msgSend(void, "sendEvent:", .{ev});
}

// Tooltip

pub const TipFn = *const fn (view: u.Id, p: u.Point) ?[]const u8;

const Reg = struct { view: objc.Object, provider: TipFn };

const tip_delay_ms: u64 = 600;

fn trackerReg(self: u.Id) ?*Reg {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

/// What `registerTooltip` made for one view, kept so `unregisterTooltip` can undo it.
const TipReg = struct { view: u.Id, reg: *Reg, tracker: objc.Object, area: objc.Object };
var tip_regs: std.ArrayList(TipReg) = .empty;

/// Gives `view` a tooltip: `provider` answers with the text for a point of the view, or null for none.
/// Replaces `addToolTipRect`: the text is drawn by the kit, inside the window.
pub fn registerTooltip(view: objc.Object, provider: TipFn) void {
    register(view, provider, false);
}

/// Like `registerTooltip`, for a view whose owner calls `unregisterTooltip` before releasing it. Only these are recorded,
/// so `tip_regs` holds no entry (and no stale view pointer) for views that live as long as the app.
pub fn registerUndoableTooltip(view: objc.Object, provider: TipFn) void {
    register(view, provider, true);
}

fn register(view: objc.Object, provider: TipFn, undoable: bool) void {
    ensureClasses();
    const reg = gpa.create(Reg) catch return;
    reg.* = .{ .view = view, .provider = provider };
    const t = tracker_class.?.msgSend(objc.Object, "new", .{});
    t.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(reg))));
    const area = newTracking(view, t.value);
    if (undoable) tip_regs.append(gpa, .{ .view = view.value, .reg = reg, .tracker = t, .area = area }) catch {};
}

/// Ends the tooltip of `view` before the caller releases it: the area leaves the view, so no event reaches the
/// tracker, and the tracker, the area and the registration are freed (they were a leak per opened popover).
pub fn unregisterTooltip(view: objc.Object) void {
    var i = tip_regs.items.len;
    while (i > 0) {
        i -= 1;
        const r = tip_regs.items[i];
        if (r.view != view.value) continue;
        _ = tip_regs.swapRemove(i);
        // A tip timer queued by the view's last mouse move must not show text for a view that is going away.
        const win = view.getProperty(u.Id, "window");
        // Looked up without `hostFor`, which would make a host and raise it. shortcut: a view already off its window
        // leaves a queued tip timer alone (it shows after `tip_delay_ms` unless another tip event moves `tip_gen`).
        if (win != null) for (hosts.items) |h| if (h.ns.value == win) hideTip(h);
        view.msgSend(void, "removeTrackingArea:", .{r.area.value});
        r.tracker.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        r.area.msgSend(void, "release", .{});
        r.tracker.msgSend(void, "release", .{});
        gpa.destroy(r.reg);
        return;
    }
}

fn trackMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const reg = trackerReg(self) orelse return;
    const win = reg.view.getProperty(u.Id, "window");
    if (win == null) return;
    const h = hostFor(u.obj(win)) orelse return;
    if (h.blocking()) return hideTip(h);
    const loc = u.obj(ev).getProperty(u.Point, "locationInWindow");
    const p = reg.view.msgSend(u.Point, "convertPoint:fromView:", .{ loc, @as(?*anyopaque, null) });
    h.pointer = h.view.msgSend(u.Point, "convertPoint:fromView:", .{ loc, @as(?*anyopaque, null) });
    const text = reg.provider(reg.view.value, p) orelse return hideTip(h);
    if (text.len == 0) return hideTip(h);
    const n = @min(text.len, h.tip_text.len);
    if (h.tip_shown and std.mem.eql(u8, h.tip_text[0..h.tip_len], text[0..n])) return;
    hideTip(h);
    @memcpy(h.tip_text[0..n], text[0..n]);
    h.tip_len = n;
    h.tip_gen += 1;
    const ctx = gpa.create(TipTimer) catch return;
    ctx.* = .{ .host = h, .gen = h.tip_gen, .win = win };
    u.onMainAfter(tip_delay_ms, ctx, tipFire);
}

fn trackExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const reg = trackerReg(self) orelse return;
    const win = reg.view.getProperty(u.Id, "window");
    if (win == null) return;
    if (hostFor(u.obj(win))) |h| hideTip(h);
}

const TipTimer = struct { host: *Host, gen: u64, win: u.Id };

fn tipFire(ctx: ?*anyopaque) callconv(.c) void {
    const t: *TipTimer = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(t);
    // The window may have closed in the meantime; the host list says whether it still exists.
    var alive = false;
    for (hosts.items) |h| if (h == t.host) {
        alive = true;
    };
    if (!alive) return;
    const h = t.host;
    if (h.tip_gen != t.gen or h.blocking() or h.tip_len == 0) return;
    showTip(h);
}

fn showTip(h: *Host) void {
    raise(h);
    const text = h.tip_text[0..h.tip_len];
    // A tooltip of several lines (a tab: title, folder, agent) is as wide as its widest line and as tall as its lines.
    var w: f64 = 0;
    var lines: usize = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |ln| {
        w = @max(w, draw.textWidth(ln, look.z(look.font.caption), if (lines == 0) tipFace(text) else .regular));
        lines += 1;
    }
    w = @min(w, lay.tip_max_w);
    const line_h = look.z(look.font.caption + look.tooltip.line_extra);
    const r = lay.tooltipRect(.{ .x = h.pointer.x, .y = h.pointer.y }, w, line_h * @as(f64, @floatFromInt(@max(lines, 1))), hostBounds(h));
    const v = tip_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(h))));
    h.view.msgSend(void, "addSubview:", .{v.value});
    floatShadow(v);
    fadeIn(v, quick_in);
    h.tip = v;
    h.tip_shown = true;
}

pub fn hideTip(h: *Host) void {
    h.tip_gen += 1;
    if (h.tip) |v| {
        v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        fadeOutRemove(v);
        h.tip = null;
    }
    h.tip_shown = false;
}

/// Replaces the text of the tooltip on screen without hiding it (live readings). Does nothing when none is shown.
pub fn refreshTip(ns: objc.Object, new_text: []const u8) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        const v = h.tip orelse return;
        if (!h.tip_shown) return;
        const n = @min(new_text.len, h.tip_text.len);
        @memcpy(h.tip_text[0..n], new_text[0..n]);
        h.tip_len = n;
        v.msgSend(void, "setNeedsDisplay:", .{true});
        return;
    };
}

fn tipDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const h = hostOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pal();
    const tip_r = look.popup.ctlR();
    draw.fillRound(b, tip_r, p.surface_raised, 1);
    draw.strokeRound(b, tip_r, p.text, look.popup.edge(), look.stroke.hairline);
    const text = h.tip_text[0..h.tip_len];
    const line_h = look.z(look.font.caption + look.tooltip.line_extra);
    var y = lay.tip_pad_y + line_h / 2;
    var i: usize = 0;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |ln| : (i += 1) {
        // The first line is the subject; the second reads in secondary, the rest in tertiary.
        const c = if (i == 0) p.text else if (i == 1) p.secondary else p.tertiary;
        draw.textMid(ln, lay.tip_pad_x, y, b.w - 2 * lay.tip_pad_x, look.z(look.font.caption), c, if (i == 0) tipFace(text) else .regular);
        y += line_h;
    }
}

/// A one-line tooltip keeps the regular face; the title of a longer one is semibold.
fn tipFace(text: []const u8) draw.Face {
    return if (std.mem.indexOfScalar(u8, text, '\n') != null) .semibold else .regular;
}

// Hover card

/// What a hover card shows. `draw` paints the content inside `body` (view coordinates, top left origin); `click` gets
/// a point in the same space.
pub const CardOps = struct {
    draw: *const fn (body: u.Rect) void,
    click: *const fn (p: u.Point) void,
};

const card_arrow_w: f64 = 18;
const card_arrow_h: f64 = 9;
const card_gap: f64 = 4;
const card_hide_ms: u64 = 220;

/// Shows a card of `w` by `h` points next to `anchor` (host coordinates, the ring or icon under the pointer): above it
/// when there is room, else below, its pointer aimed at the anchor's centre. Replaces any card already shown.
pub fn showCard(ns: objc.Object, anchor: u.Rect, w: f64, h: f64, ops: *const CardOps) void {
    const host = hostFor(ns) orelse return;
    if (host.card != null) removeCard(host);
    const hb = hostBounds(host);
    const total_h = h + card_arrow_h;
    const up = anchor.y - card_gap - total_h < 4; // no room above: the card goes below and points up
    const cx = anchor.x + anchor.w / 2;
    const x = std.math.clamp(cx - w / 2, 8, @max(8, hb.w - w - 8));
    const y = if (up) anchor.y + anchor.h + card_gap else anchor.y - card_gap - total_h;
    host.card_body = .{ .x = 0, .y = if (up) card_arrow_h else 0, .w = w, .h = h };
    host.card_arrow_x = std.math.clamp(cx - x, 22, w - 22);
    host.card_arrow_up = up;
    host.card_ops = ops;
    const v = card_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = x, .y = y, .w = w, .h = total_h }});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(host))));
    addTracking(v, v.value);
    host.view.msgSend(void, "addSubview:", .{v.value});
    floatShadow(v);
    fadeIn(v, quick_in);
    host.card = v;
    host.card_gen += 1;
}

fn removeCard(h: *Host) void {
    h.card_gen += 1;
    if (h.card) |v| {
        v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        fadeOutRemove(v);
        h.card = null;
    }
    h.card_ops = null;
}

pub fn hideCard(ns: objc.Object) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        removeCard(h);
    };
}

/// Whether the card on screen is the one drawn by `ops`.
pub fn cardShown(ns: objc.Object, ops: *const CardOps) bool {
    for (hosts.items) |h| if (h.ns.value == ns.value) return h.card != null and h.card_ops == ops;
    return false;
}

/// The pointer is over the source or the card: cancels a scheduled hide.
pub fn cardKeep(ns: objc.Object) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        h.card_gen += 1;
    };
}

const CardTimer = struct { host: *Host, gen: u64 };

/// The pointer left the source or the card: the card goes after a short grace unless the pointer is back.
pub fn cardLeave(ns: objc.Object) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        if (h.card == null) return;
        h.card_gen += 1;
        const t = gpa.create(CardTimer) catch return;
        t.* = .{ .host = h, .gen = h.card_gen };
        u.onMainAfter(card_hide_ms, t, cardTimerFire);
        return;
    };
}

fn cardTimerFire(ctx: ?*anyopaque) callconv(.c) void {
    const t: *CardTimer = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(t);
    var alive = false;
    for (hosts.items) |h| if (h == t.host) {
        alive = true;
    };
    if (alive and t.host.card_gen == t.gen) removeCard(t.host);
}

/// Redraws the card on screen (live readings).
pub fn refreshCard(ns: objc.Object) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        if (h.card) |v| v.msgSend(void, "setNeedsDisplay:", .{true});
    };
}

fn cardDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const h = hostOf(self) orelse return;
    const ops = h.card_ops orelse return;
    const body = h.card_body;
    const fill = ground(pal());
    panelBackground(body, look.z(look.popup.cardR()));
    // The pointer: a small triangle on the side facing the anchor.
    const ax = h.card_arrow_x;
    const path = u.cls("NSBezierPath").msgSend(objc.Object, "bezierPath", .{});
    if (h.card_arrow_up) {
        path.msgSend(void, "moveToPoint:", .{u.Point{ .x = ax - card_arrow_w / 2, .y = body.y + 0.5 }});
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = ax, .y = 0 }});
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = ax + card_arrow_w / 2, .y = body.y + 0.5 }});
    } else {
        const by = body.y + body.h;
        path.msgSend(void, "moveToPoint:", .{u.Point{ .x = ax - card_arrow_w / 2, .y = by - 0.5 }});
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = ax, .y = by + card_arrow_h }});
        path.msgSend(void, "lineToPoint:", .{u.Point{ .x = ax + card_arrow_w / 2, .y = by - 0.5 }});
    }
    path.msgSend(void, "closePath", .{});
    draw.col(fill, 1).msgSend(void, "setFill", .{});
    path.msgSend(void, "fill", .{});
    ops.draw(body);
}

fn cardDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hostOf(self) orelse return;
    const ops = h.card_ops orelse return;
    ops.click(pointerOf(self, ev));
}

fn cardEntered(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const h = hostOf(self) orelse return;
    h.card_gen += 1;
}

fn cardExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const h = hostOf(self) orelse return;
    cardLeave(h.ns);
}

// Context menu

pub const Item = struct {
    title: []const u8 = "",
    rule: bool = false,
    enabled: bool = true,
    checked: bool = false,
    destructive: bool = false,
    key: []const u8 = "",
    tag: i64 = 0,
    children: []const Item = &.{},
    /// The title in this colour (a group's colour in "Move to group").
    tint: ?theme.Color = null,
    /// An SF Symbol name before the title ("plus" on New group). A string literal.
    glyph: [:0]const u8 = "",
    /// A second, smaller line under the title: why a row is in the state it is.
    note: []const u8 = "",
    /// A small heading over the rows that follow it; it cannot be picked.
    header: bool = false,
    /// The smallest width of the submenu in `children`; 0 is the usual one.
    children_w: f64 = 0,
};

pub const PickFn = *const fn (ctx: ?*anyopaque, tag: i64) void;

const max_levels = 5;

/// One open list: the menu itself, or a submenu beside a row of the level before it.
const Level = struct {
    menu: *Menu,
    idx: usize,
    view: objc.Object,
    items: []const Item,
    /// The row of the level before that opened this one.
    parent_row: usize = 0,
    selected: ?usize = null,
    scroll: f64 = 0,
};

const Menu = struct {
    host: *Host,
    scrim: objc.Object,
    arena: std.heap.ArenaAllocator,
    levels: [max_levels]Level = undefined,
    n: usize = 0,
    /// The level the arrow keys work in.
    key_level: usize = 0,
    ctx: ?*anyopaque,
    on_pick: PickFn,
    /// The last pointer position over the row that opened the submenu, the tip of the dead zone.
    apex: u.Point = .{ .x = 0, .y = 0 },
    /// The control the menu belongs to, in host coordinates.
    opener: ?lay.Rect = null,
    /// Tells a hover timer that its menu or its hover is gone.
    gen: u64 = 0,
};

/// Numbers every hover, across menus, so a timer never acts on a later menu at the same address.
var hover_gen: u64 = 0;

fn dupeItems(a: std.mem.Allocator, src: []const Item) ![]const Item {
    const out = try a.alloc(Item, src.len);
    for (src, 0..) |it, i| {
        out[i] = it;
        out[i].title = try a.dupe(u8, it.title);
        out[i].key = try a.dupe(u8, it.key);
        out[i].note = try a.dupe(u8, it.note);
        out[i].children = try dupeItems(a, it.children);
    }
    return out;
}

const max_items = 96;

fn layoutItems(items: []const Item, buf: *[max_items]lay.MenuItem) []lay.MenuItem {
    const n = @min(items.len, max_items);
    for (items[0..n], 0..) |it, i| buf[i] = .{ .title = it.title, .rule = it.rule, .header = it.header, .enabled = it.enabled, .note = it.note.len > 0 };
    return buf[0..n];
}

fn hasChecks(items: []const Item) bool {
    for (items) |it| if (it.checked) return true;
    return false;
}

/// Where a row's words start, from the row's left edge: after the check gutter (when a row of the list is checked) and the icon.
fn textInset(it: Item, gutter: bool) f64 {
    const M = look.menu;
    return look.z(M.item_pad + (if (gutter) M.check + M.icon_gap else 0) + (if (it.glyph.len > 0) M.icon + M.icon_gap else 0));
}

/// The width the longest row needs, between the smallest width of the menu and `max_w`.
fn menuWidth(items: []const Item, min_w: f64) f64 {
    const M = look.menu;
    const gutter = hasChecks(items);
    var w = look.z(min_w);
    for (items[0..@min(items.len, max_items)]) |it| {
        if (it.rule) continue;
        var row = textInset(it, gutter) + draw.textWidth(it.title, look.z(look.font.body), .regular) + 4;
        if (it.children.len > 0) row += look.z(M.key_gap);
        if (it.key.len > 0) row += look.z(M.key_gap) + draw.textWidth(it.key, look.z(look.font.label), .regular);
        const note = textInset(it, gutter) + draw.textWidth(it.note, look.z(look.font.caption), .regular) + 4;
        w = @max(w, @max(row, note) + look.z(M.item_pad) + 2 * lay.menuPad());
    }
    return @min(@ceil(w), look.z(@max(M.max_w, min_w)));
}

/// Opens a context menu with its top left at `p` (a point of `view`). One menu at a time; an open one is replaced.
/// Items are copied. `on_pick` runs once with the item's tag, after the menu has closed. A menu that belongs to a control
/// uses `showMenuBelow`.
pub fn showMenu(ns: objc.Object, view: objc.Object, p: u.Point, items: []const Item, ctx: ?*anyopaque, on_pick: PickFn) void {
    const h = hostFor(ns) orelse return;
    var buf: [max_items]lay.MenuItem = undefined;
    const at = toHost(h, view, p);
    openMenu(h, lay.fit(.{ .x = at.x, .y = at.y }, menuWidth(items, look.menu.width), lay.menuViewH(layoutItems(items, &buf)), hostBounds(h)), items, ctx, on_pick);
}

/// A menu that belongs to a control: it opens 4 under `rect` (of `view`), or 4 over it when there is no room below, and never
/// covers it. `right` aligns the right edges, for controls at the right end of a row.
pub fn showMenuBelow(ns: objc.Object, view: objc.Object, rect: u.Rect, right: bool, items: []const Item, ctx: ?*anyopaque, on_pick: PickFn) void {
    showMenuWide(ns, view, rect, right, look.menu.width, items, ctx, on_pick);
}

/// `showMenuBelow` with a smallest width other than 248 (at 100 percent zoom).
pub fn showMenuWide(ns: objc.Object, view: objc.Object, rect: u.Rect, right: bool, width: f64, items: []const Item, ctx: ?*anyopaque, on_pick: PickFn) void {
    const h = hostFor(ns) orelse return;
    var buf: [max_items]lay.MenuItem = undefined;
    const a = rectToHost(h, view, rect);
    openMenu(h, lay.menuBelow(.{ .x = a.x, .y = a.y, .w = a.w, .h = a.h }, menuWidth(items, width), lay.menuViewH(layoutItems(items, &buf)), right, hostBounds(h)), items, ctx, on_pick);
    if (h.menu) |m| m.opener = .{ .x = a.x, .y = a.y, .w = a.w, .h = a.h };
}

fn openMenu(h: *Host, r: lay.Rect, items: []const Item, ctx: ?*anyopaque, on_pick: PickFn) void {
    hideTip(h);
    closeMenu(h);
    const m = gpa.create(Menu) catch return;
    m.* = .{ .host = h, .scrim = undefined, .arena = std.heap.ArenaAllocator.init(gpa), .ctx = ctx, .on_pick = on_pick };
    const copy = dupeItems(m.arena.allocator(), items) catch {
        m.arena.deinit();
        gpa.destroy(m);
        return;
    };
    m.scrim = makeScrim(h, .menu, 0);
    h.menu = m;
    pushLevel(m, copy, r, 0);
    _ = h.ns.msgSend(bool, "makeFirstResponder:", .{m.levels[0].view.value});
}

fn pushLevel(m: *Menu, items: []const Item, r: lay.Rect, parent_row: usize) void {
    const l = &m.levels[m.n];
    const v = menu_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }});
    l.* = .{ .menu = m, .idx = m.n, .view = v, .items = items, .parent_row = parent_row };
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(l))));
    m.host.view.msgSend(void, "addSubview:", .{v.value});
    floatShadow(v);
    addTracking(v, v.value);
    m.n += 1;
    fadeIn(v, quick_in);
}

/// Opens the submenu of row `i` beside it. The parent list stays. `by_key` also moves the arrow keys into it.
fn openSub(l: *Level, i: usize, by_key: bool) void {
    const m = l.menu;
    if (m.n > l.idx + 1 and m.levels[l.idx + 1].parent_row == i) {
        if (by_key) enterSub(m, l.idx + 1);
        return;
    }
    closeLevels(m, l.idx + 1);
    if (m.n == max_levels) return;
    const it = l.items[i];
    var buf: [max_items]lay.MenuItem = undefined;
    const row_y = lay.menuItemTop(layoutItems(l.items, &buf), i) - l.scroll;
    const f = l.view.getProperty(u.Rect, "frame");
    const w = menuWidth(it.children, if (it.children_w > 0) it.children_w else look.menu.sub_width);
    var sub: [max_items]lay.MenuItem = undefined;
    const h = lay.menuViewH(layoutItems(it.children, &sub));
    pushLevel(m, it.children, lay.submenuRect(.{ .x = f.x, .y = f.y, .w = f.w, .h = f.h }, f.y + row_y, w, h, hostBounds(m.host)), i);
    select(l, i);
    if (by_key) enterSub(m, l.idx + 1);
}

fn enterSub(m: *Menu, k: usize) void {
    m.key_level = k;
    const l = &m.levels[k];
    var buf: [max_items]lay.MenuItem = undefined;
    if (l.selected == null) keySelect(l, lay.menuNext(layoutItems(l.items, &buf), null, 1));
}

/// Closes every level from `keep` on.
fn closeLevels(m: *Menu, keep: usize) void {
    while (m.n > keep) {
        m.n -= 1;
        const v = m.levels[m.n].view;
        v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
        fadeOutRemove(v);
    }
    m.key_level = @min(m.key_level, m.n -| 1);
}

pub fn closeMenu(h: *Host) void {
    if (h.menu) |m| {
        destroyMenu(m, true);
    }
}

fn destroyMenu(m: *Menu, refocus: bool) void {
    const h = m.host;
    h.menu = null;
    freeScrim(m.scrim);
    closeLevels(m, 0);
    m.arena.deinit();
    gpa.destroy(m);
    if (refocus) focusBack(h);
}

fn levelOf(self: u.Id) ?*Level {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn menuDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const l = levelOf(self) orelse return;
    const M = look.menu;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pal();
    panelBackground(b, look.popup.menuR());
    draw.saveState();
    draw.clipRound(b, look.popup.menuR());
    defer draw.restoreState();
    const gutter = hasChecks(l.items);
    var buf: [max_items]lay.MenuItem = undefined;
    const x0 = lay.menuPad();
    const w = b.w - 2 * x0;
    const pad = look.z(M.item_pad);
    var y: f64 = lay.menuPad() - l.scroll;
    for (l.items[0..@min(l.items.len, max_items)], layoutItems(l.items, &buf), 0..) |it, li, i| {
        const h = lay.menuItemH(li);
        defer y += h;
        if (it.rule) {
            draw.fillRect(.{ .x = x0 + pad, .y = y + look.z(M.rule_gap), .w = w - 2 * pad, .h = look.stroke.hairline }, p.text, look.popup.edge());
            continue;
        }
        if (it.header) {
            draw.textMid(it.title, x0 + pad, y + h / 2, w - 2 * pad, look.z(look.font.caption), p.tertiary, .semibold);
            continue;
        }
        const on = l.selected == i;
        if (on) draw.fillRound(.{ .x = x0, .y = y, .w = w, .h = h }, look.z(M.item_radius), p.accent, 1);
        const ink = if (on) p.accent_fg else if (it.destructive) p.danger else it.tint orelse p.text;
        const soft = if (on) p.accent_fg else p.secondary;
        draw.saveState();
        defer draw.restoreState();
        if (!it.enabled) draw.setAlpha(look.alpha.disabled);
        const cy = if (it.note.len > 0) y + look.z(14) else y + h / 2;
        var ix = x0 + pad;
        if (gutter) {
            if (it.checked) draw.symbolAt("checkmark", ix + look.z(M.check) / 2, cy, look.z(look.font.caption), look.weight.semibold, ink, 1);
            ix += look.z(M.check + M.icon_gap);
        }
        // The icon is quieter than the words; a red or tinted row keeps its colour.
        if (it.glyph.len > 0) draw.symbolAt(it.glyph, ix + look.z(M.icon) / 2, cy, look.z(look.font.label), look.weight.medium, if (it.destructive or it.tint != null) ink else soft, 1);
        const tx = x0 + textInset(it, gutter);
        var right = x0 + w - pad;
        if (it.children.len > 0) {
            draw.symbolAt("chevron.right", right - look.z(4), y + h / 2, look.z(look.font.caption - 1), look.weight.semibold, soft, 1);
            right -= look.z(M.key_gap);
        }
        if (it.key.len > 0) {
            const kw = draw.textWidth(it.key, look.z(look.font.label), .regular);
            draw.textMid(it.key, right - kw, cy, kw + 2, look.z(look.font.label), if (on) p.accent_fg else p.tertiary, .regular);
            right -= kw + look.z(look.space.md);
        }
        draw.textMid(it.title, tx, cy, right - tx, look.z(look.font.body), ink, .regular);
        if (it.note.len > 0) draw.textMid(it.note, tx, y + look.z(30), right - tx, look.z(look.font.caption), if (on) p.accent_fg else p.tertiary, .regular);
    }
}

fn select(l: *Level, i: ?usize) void {
    if (l.selected == i) return;
    l.selected = i;
    l.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// A row reached with the keyboard: it scrolls into view and VoiceOver says it.
fn keySelect(l: *Level, i: ?usize) void {
    select(l, i);
    const k = i orelse return;
    var buf: [max_items]lay.MenuItem = undefined;
    l.scroll = @max(0, lay.menuReveal(layoutItems(l.items, &buf), k, l.scroll, l.view.getProperty(u.Rect, "bounds").h));
    var b: [400]u8 = undefined;
    a11y.announce(l.menu.host.ns, itemWords(&b, l.items[k]), true);
}

const HoverTimer = struct { host: *Host, gen: u64, level: usize, row: usize };

fn menuMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const l = levelOf(self) orelse return;
    const m = l.menu;
    const p = pointerOf(self, ev);
    const at = toHost(m.host, l.view, p);
    var buf: [max_items]lay.MenuItem = undefined;
    const hit = lay.menuHit(layoutItems(l.items, &buf), p.y + l.scroll);
    // The pointer is in this list, so the rows that lead to it stay lit.
    for (1..l.idx + 1) |k| select(&m.levels[k - 1], m.levels[k].parent_row);
    m.key_level = l.idx;
    if (m.n > l.idx + 1) {
        const sub = &m.levels[l.idx + 1];
        if (hit == sub.parent_row) {
            m.apex = at;
            m.gen = 0;
            return select(l, hit);
        }
        const f = sub.view.getProperty(u.Rect, "frame");
        if (lay.towardSubmenu(.{ .x = m.apex.x, .y = m.apex.y }, .{ .x = at.x, .y = at.y }, .{ .x = f.x, .y = f.y, .w = f.w, .h = f.h })) {
            // On the way to the submenu: only a pointer that rests here takes the row.
            if (hit) |i| armHover(l, i);
            return;
        }
        closeLevels(m, l.idx + 1);
    }
    if (l.selected == hit and m.gen != 0) return;
    select(l, hit);
    m.gen = 0;
    if (hit) |i| if (l.items[i].children.len > 0) {
        m.apex = at;
        armHover(l, i);
    };
}

fn armHover(l: *Level, i: usize) void {
    const t = gpa.create(HoverTimer) catch return;
    hover_gen += 1;
    l.menu.gen = hover_gen;
    t.* = .{ .host = l.menu.host, .gen = hover_gen, .level = l.idx, .row = i };
    u.onMainAfter(look.menu.hover_ms, t, hoverFire);
}

fn hoverFire(ctx: ?*anyopaque) callconv(.c) void {
    const t: *HoverTimer = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(t);
    var alive = false;
    for (hosts.items) |h| if (h == t.host) {
        alive = true;
    };
    if (!alive) return;
    const m = t.host.menu orelse return;
    if (m.gen != t.gen or t.level >= m.n) return;
    m.gen = 0;
    const l = &m.levels[t.level];
    select(l, t.row);
    if (l.items[t.row].children.len > 0) openSub(l, t.row, false) else closeLevels(m, t.level + 1);
}

fn menuDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const l = levelOf(self) orelse return;
    var buf: [max_items]lay.MenuItem = undefined;
    if (lay.menuHit(layoutItems(l.items, &buf), pointerOf(self, ev).y + l.scroll)) |i| menuChoose(l, i, false);
}

fn menuChoose(l: *Level, i: usize, by_key: bool) void {
    if (i >= l.items.len or !l.items[i].enabled or l.items[i].rule or l.items[i].header) return;
    if (l.items[i].children.len > 0) return openSub(l, i, by_key);
    const m = l.menu;
    const cb = m.on_pick;
    const ctx = m.ctx;
    const tag = l.items[i].tag;
    closeMenu(m.host);
    cb(ctx, tag);
}

fn menuScroll(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const l = levelOf(self) orelse return;
    var buf: [max_items]lay.MenuItem = undefined;
    const max_scroll = @max(0, lay.menuHeight(layoutItems(l.items, &buf)) - u.obj(self).getProperty(u.Rect, "bounds").h);
    const to = std.math.clamp(l.scroll - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, max_scroll);
    if (to == l.scroll) return;
    l.scroll = to;
    closeLevels(l.menu, l.idx + 1);
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

/// Keys go to the first list; they work in the innermost one that the keyboard or the pointer entered.
fn menuKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const root = levelOf(self) orelse return;
    const m = root.menu;
    const l = &m.levels[m.key_level];
    var buf: [max_items]lay.MenuItem = undefined;
    const li = layoutItems(l.items, &buf);
    m.gen = 0;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        // Escape closes one level.
        53 => if (m.n > 1) closeLevels(m, m.n - 1) else closeMenu(m.host),
        123 => if (m.n > 1) closeLevels(m, @max(1, l.idx)), // left
        124 => if (l.selected) |i| if (l.items[i].children.len > 0) openSub(l, i, true), // right
        36, 76, 49 => if (l.selected) |i| menuChoose(l, i, true), // return, enter, space
        125, 126, 48 => |code| {
            const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
            closeLevels(m, l.idx + 1);
            keySelect(l, lay.menuNext(li, l.selected, if (code == 126 or (code == 48 and shift)) -1 else 1));
        },
        else => {
            const chars = u.obj(ev).msgSend(u.Id, "charactersIgnoringModifiers", .{});
            if (chars == null) return;
            const s = u.utf8(u.obj(chars));
            if (s.len == 0) return;
            const i = lay.menuTypeSelect(li, l.selected, s[0]) orelse return;
            closeLevels(m, l.idx + 1);
            keySelect(l, i);
        },
    }
}

// Confirm, alert and prompt dialogs

pub const Role = enum { normal, default, danger };
pub const Button = struct { label: []const u8, role: Role = .normal };

pub const DialogOpts = struct {
    title: []const u8,
    body: []const u8 = "",
    buttons: []const Button,
    /// File paths or other lines in a sunken list under the body (the delete confirmation).
    list: []const []const u8 = &.{},
    /// A one line text field with this initial text when set.
    input: ?[]const u8 = null,
    placeholder: []const u8 = "",
    /// 0 picks 380, or 520 with a list.
    width: f64 = 0,
    /// A check box under the body; the callback's text is "apply" when it is ticked.
    checkbox: []const u8 = "",
    /// Each line of `list` has its own "Keep" check box (at most `max_keeps`); the callback's text is the numbers of the
    /// lines left ticked, each followed by a comma ("0,2,"). Nothing is ticked at first.
    keep_list: bool = false,
    /// Asked with the field's text: "" when the action may run, else why not. The action's button is dim until then, and a
    /// press shows the reason under the field in place of closing.
    check: ?*const fn (ctx: ?*anyopaque, text: []const u8) []const u8 = null,
};

pub const max_keeps = 32;

pub const DialogFn = *const fn (ctx: ?*anyopaque, button: usize, text: []const u8) void;

const Dialog = struct {
    host: *Host,
    view: objc.Object,
    scrim: objc.Object,
    field: ?objc.Object = null,
    arena: std.heap.ArenaAllocator,
    title: []const u8,
    body: []const u8,
    buttons: []const Button,
    list: []const []const u8,
    ctx: ?*anyopaque,
    cb: DialogFn,
    // layout, in the card's own coordinates
    body_y: f64 = 0,
    body_h: f64 = 0,
    list_y: f64 = 0,
    list_h: f64 = 0,
    list_scroll: f64 = 0,
    input_y: f64 = 0,
    btn_y: f64 = 0,
    btns: lay.ButtonLayout = .{},
    hover: ?usize = null,
    check_label: []const u8 = "",
    check_y: f64 = 0,
    checked: bool = false,
    keep_list: bool = false,
    keeps: [max_keeps]bool = @splat(false),
    title_h: f64 = 0,
    /// The control the Tab key is on, for the focus ring; null until Tab is used.
    focus: ?usize = null,
    check: ?*const fn (ctx: ?*anyopaque, text: []const u8) []const u8 = null,
    /// Why the action did not run, shown under the field until the text changes.
    problem: []const u8 = "",

    fn whyNot(d: *const Dialog) []const u8 {
        const f = d.field orelse return "";
        return if (d.check) |c| c(d.ctx, u.utf8(f.msgSend(objc.Object, "stringValue", .{}))) else "";
    }
    fn keepN(d: *const Dialog) usize {
        return if (d.keep_list) @min(d.list.len, max_keeps) else 0;
    }
    fn controlN(d: *const Dialog) usize {
        return d.keepN() + @intFromBool(d.check_label.len > 0) + d.btns.n;
    }
    /// Control `i` in Tab order: the lines' check boxes, the check box, the buttons.
    fn control(d: *const Dialog, i: usize) union(enum) { keep: usize, check, button: usize } {
        const k = d.keepN();
        if (i < k) return .{ .keep = i };
        if (d.check_label.len > 0 and i == k) return .check;
        return .{ .button = i - k - @intFromBool(d.check_label.len > 0) };
    }
    /// The button whose words end with a dim "esc": the safe answer beside an action.
    fn escButton(d: *const Dialog) ?usize {
        if (d.buttons.len < 2) return null;
        for (d.buttons, 0..) |b, i| if (b.role == .normal) return i;
        return null;
    }
};

fn dialogGap() f64 {
    return look.z(look.dialog.gap);
}
fn fieldH() f64 {
    return look.z(look.dialog.field_h);
}
fn escW() f64 {
    return look.z(look.dialog.esc_gap) + draw.textWidth("esc", look.z(look.font.caption), .regular);
}
fn listLine() f64 {
    return look.z(look.dialog.list_line);
}
fn checkH() f64 {
    return look.z(look.dialog.check_h);
}
fn checkBox() f64 {
    return look.z(look.dialog.check_box);
}

/// Shows a dialog over the window. `cb` runs once, after the dialog is gone, with the button index
/// (`cancelled` for Escape or a click outside) and the text of the field.
pub fn dialog(ns: objc.Object, o: DialogOpts, ctx: ?*anyopaque, cb: DialogFn) void {
    const h = hostFor(ns) orelse return cb(ctx, cancelled, "");
    hideTip(h);
    if (h.dialog != null) finishDialog(h, cancelled);
    const d = gpa.create(Dialog) catch return cb(ctx, cancelled, "");
    d.* = .{ .host = h, .view = undefined, .scrim = undefined, .arena = std.heap.ArenaAllocator.init(gpa), .title = "", .body = "", .buttons = &.{}, .list = &.{}, .ctx = ctx, .cb = cb };
    const a = d.arena.allocator();
    d.title = a.dupe(u8, o.title) catch "";
    d.body = a.dupe(u8, o.body) catch "";
    const bs = a.alloc(Button, o.buttons.len) catch return cb(ctx, cancelled, "");
    for (o.buttons, 0..) |b, i| bs[i] = .{ .label = a.dupe(u8, b.label) catch "", .role = b.role };
    d.buttons = bs;
    const ls = a.alloc([]const u8, o.list.len) catch return cb(ctx, cancelled, "");
    for (o.list, 0..) |s, i| ls[i] = a.dupe(u8, s) catch "";
    d.list = ls;
    d.keep_list = o.keep_list;
    d.check = o.check;

    const pad = lay.confirmPad();
    const hb = hostBounds(h);
    var widths: [lay.max_buttons]f64 = undefined;
    const nb = @min(bs.len, lay.max_buttons);
    for (bs[0..nb], 0..) |b, i| widths[i] = draw.textWidth(b.label, look.z(look.font.label), .semibold) + (if (d.escButton() == i) escW() else 0);
    // A narrow window at a large zoom: the text wraps to the card that fits. Long button names make the card wider.
    const wish = look.z(if (o.width > 0) o.width else if (o.list.len > 0) look.dialog.list_width else look.dialog.width);
    const width = @min(@max(wish, lay.buttonsW(widths[0..nb]) + 2 * pad), hb.w - 2 * lay.edge);
    const inner = width - 2 * pad;
    d.title_h = draw.textHeight(d.title, inner, look.z(look.dialog.title), .semibold);
    var y: f64 = pad + d.title_h;
    d.body_h = draw.textHeight(d.body, inner, look.z(look.font.body), .regular);
    if (d.body_h > 0) {
        y += look.z(look.dialog.title_gap);
        d.body_y = y;
        y += d.body_h;
    }
    if (ls.len > 0) {
        y += dialogGap();
        d.list_y = y;
        d.list_h = @min(look.z(look.dialog.list_max_h), @as(f64, @floatFromInt(ls.len)) * listLine() + 2 * look.space.md);
        y += d.list_h;
    }
    if (o.input != null) {
        y += dialogGap();
        d.input_y = y;
        y += fieldH();
        if (o.check != null) y += look.z(look.dialog.problem_h);
    }
    if (o.checkbox.len > 0) {
        d.check_label = a.dupe(u8, o.checkbox) catch "";
        y += dialogGap();
        d.check_y = y;
        y += checkH();
    }
    y += look.z(look.dialog.buttons_gap);
    d.btn_y = y;
    y += lay.buttonH() + pad;

    const card = lay.centered(width, y, hb);
    d.scrim = makeScrim(h, .dialog, look.alpha.scrim);
    d.view = dialog_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = card.x, .y = card.y, .w = card.w, .h = card.h }});
    d.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    d.btns = lay.buttonRow(.{ .x = 0, .y = 0, .w = card.w, .h = card.h }, d.btn_y, widths[0..nb]);
    h.view.msgSend(void, "addSubview:", .{d.view.value});
    floatShadow(d.view);
    addTracking(d.view, d.view.value);
    h.dialog = d;
    if (o.input) |initial| {
        const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = pad + look.z(look.dialog.field_pad), .y = d.input_y + (fieldH() - look.z(18)) / 2, .w = inner - 2 * look.z(look.dialog.field_pad), .h = look.z(18) }});
        f.msgSend(void, "setStringValue:", .{u.strn(initial).value});
        f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{look.z(look.font.body)}).value});
        draw.placeholder(f, o.placeholder, pal());
        f.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
        f.msgSend(void, "setDrawsBackground:", .{false});
        f.msgSend(void, "setBordered:", .{false});
        f.msgSend(void, "setAccessibilityLabel:", .{u.strn(o.title).value});
        f.msgSend(void, "setBezeled:", .{false});
        f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
        f.msgSend(void, "setDelegate:", .{dlg_delegate.?.value});
        d.view.msgSend(void, "addSubview:", .{f.value});
        f.msgSend(void, "release", .{}); // the dialog view owns the field; `d.field` is a borrowed pointer
        d.field = f;
    }
    fadeIn(d.view, slow);
    if (d.field) |f| {
        _ = h.ns.msgSend(bool, "makeFirstResponder:", .{f.value});
        // The field editor now holds the text: select it all, like a rename.
        const fr = h.ns.getProperty(objc.Object, "firstResponder");
        fr.msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
    } else _ = h.ns.msgSend(bool, "makeFirstResponder:", .{d.view.value});
    var said: [600]u8 = undefined;
    a11y.announce(h.ns, a11y_text.dialogLabel(&said, d.title, d.body), true);
}

/// A one button notice.
pub fn alert(ns: objc.Object, title: []const u8, body: []const u8) void {
    dialog(ns, .{ .title = title, .body = body, .buttons = &.{.{ .label = "OK", .role = .default }} }, null, noopDialog);
}

fn noopDialog(_: ?*anyopaque, _: usize, _: []const u8) void {}

/// The common yes or no: Cancel at the left, `action` at the right.
pub const YesFn = *const fn (ctx: ?*anyopaque) void;

const YesCtx = struct { ctx: ?*anyopaque, on_yes: YesFn, on_no: ?YesFn };

fn yesAdapter(c: ?*anyopaque, button: usize, _: []const u8) void {
    const y: *YesCtx = @ptrCast(@alignCast(c.?));
    const on_yes = y.on_yes;
    const on_no = y.on_no;
    const ctx = y.ctx;
    gpa.destroy(y);
    if (button == 1) on_yes(ctx) else if (on_no) |f| f(ctx);
}

pub fn confirm(ns: objc.Object, title: []const u8, body: []const u8, action: []const u8, danger: bool, ctx: ?*anyopaque, on_yes: YesFn, on_no: ?YesFn) void {
    ask(ns, .{ .title = title, .body = body, .buttons = &.{} }, "Cancel", action, danger, ctx, on_yes, on_no);
}

/// `confirm` with words for the safe answer that say what happens ("Keep open"). It is what Escape and a click outside do.
/// `o` gives the title, the body and an optional list; its buttons are replaced.
pub fn ask(ns: objc.Object, o: DialogOpts, safe: []const u8, action: []const u8, danger: bool, ctx: ?*anyopaque, on_yes: YesFn, on_no: ?YesFn) void {
    // The self test driver (src/testing/selftest.zig) answers every question for itself; real use leaves this null.
    if (confirm_flag.auto_answer) |answer| {
        if (answer) on_yes(ctx) else if (on_no) |f| f(ctx);
        return;
    }
    const y = gpa.create(YesCtx) catch return;
    y.* = .{ .ctx = ctx, .on_yes = on_yes, .on_no = on_no };
    var opts = o;
    opts.buttons = &.{ .{ .label = safe }, .{ .label = action, .role = if (danger) .danger else .default } };
    dialog(ns, opts, y, yesAdapter);
}

fn dialogOf(self: u.Id) ?*Dialog {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn destroyDialog(d: *Dialog) void {
    const h = d.host;
    h.dialog = null;
    freeScrim(d.scrim);
    d.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    if (d.field) |f| f.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    fadeOutRemove(d.view);
    d.arena.deinit();
    gpa.destroy(d);
}

fn finishDialog(h: *Host, button: usize) void {
    const d = h.dialog orelse return;
    if (button < d.buttons.len and d.buttons[button].role != .normal) {
        d.problem = d.whyNot();
        if (d.problem.len > 0) {
            a11y.announce(h.ns, d.problem, true);
            return d.view.msgSend(void, "setNeedsDisplay:", .{true});
        }
    }
    var text_buf: [512]u8 = undefined;
    var text: []const u8 = if (d.checked) "apply" else "";
    if (d.keep_list) {
        var w = std.Io.Writer.fixed(&text_buf);
        for (d.keeps[0..@min(d.list.len, max_keeps)], 0..) |on, i| if (on) w.print("{d},", .{i}) catch {};
        text = w.buffered();
    }
    if (d.field) |f| {
        const s = u.utf8(f.msgSend(objc.Object, "stringValue", .{}));
        const n = @min(s.len, text_buf.len);
        @memcpy(text_buf[0..n], s[0..n]);
        text = text_buf[0..n];
    }
    const cb = d.cb;
    const ctx = d.ctx;
    destroyDialog(d);
    focusBack(h);
    cb(ctx, button, text);
}

/// Return picks the default button; with only a danger action, the safe one.
fn defaultButton(d: *const Dialog) ?usize {
    for (d.buttons, 0..) |b, i| if (b.role == .default) return i;
    for (d.buttons, 0..) |b, i| if (b.role == .normal) return i;
    return null;
}

fn dialogDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const d = dialogOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pal();
    panelBackground(b, look.popup.cardR());
    const pad = lay.confirmPad();
    const inner = b.w - 2 * pad;
    draw.textWrapped(d.title, .{ .x = pad, .y = pad, .w = inner, .h = d.title_h + 4 }, look.z(look.dialog.title), p.text, .semibold);
    draw.textWrapped(d.body, .{ .x = pad, .y = d.body_y, .w = inner, .h = d.body_h + 4 }, look.z(look.font.body), p.secondary, .regular);
    if (d.list.len > 0) {
        const well = u.Rect{ .x = pad, .y = d.list_y, .w = inner, .h = d.list_h };
        draw.fillRound(well, look.popup.ctlR(), p.background, 1);
        draw.strokeRound(well, look.popup.ctlR(), p.text, look.alpha.border, look.stroke.hairline);
        draw.saveState();
        draw.clipRound(well, look.popup.ctlR());
        for (d.list, 0..) |line, i| {
            const y = d.list_y + look.space.md + @as(f64, @floatFromInt(i)) * listLine() - d.list_scroll;
            if (y + listLine() < d.list_y or y > d.list_y + d.list_h) continue;
            if (d.keep_list and i < max_keeps) {
                // A box and the word Keep at the line's end: ticked, the agent stays open.
                const box = u.Rect{ .x = pad + inner - look.space.md - checkBox(), .y = y + (listLine() - checkBox()) / 2, .w = checkBox(), .h = checkBox() };
                if (d.keeps[i]) draw.fillRound(box, look.radius.glyph, p.accent, 1) else draw.strokeRound(box, look.radius.glyph, p.text, look.alpha.border_focused, look.stroke.hairline);
                if (d.keeps[i]) draw.symbolAt("checkmark", box.x + box.w / 2, box.y + box.h / 2, look.z(look.dialog.check_glyph), look.weight.bold, p.accent_fg, 1);
                const kw = draw.textWidth("Keep", look.z(look.font.caption), .regular);
                draw.textMid("Keep", box.x - look.space.md - kw, y + listLine() / 2, kw + 2, look.z(look.font.caption), p.secondary, .regular);
                draw.textMid(line, pad + look.space.md, y + listLine() / 2, inner - 4 * look.space.md - checkBox() - kw, look.z(look.font.label), p.text, .regular);
                continue;
            }
            draw.textMid(line, pad + look.space.md, y + listLine() / 2, inner - 2 * look.space.md, look.z(look.font.label), p.text, .regular);
        }
        draw.restoreState();
    }
    if (d.check_label.len > 0) {
        const box = u.Rect{ .x = pad, .y = d.check_y + (checkH() - checkBox()) / 2, .w = checkBox(), .h = checkBox() };
        if (d.checked) draw.fillRound(box, look.radius.glyph, p.accent, 1) else draw.strokeRound(box, look.radius.glyph, p.text, look.alpha.border_focused, look.stroke.hairline);
        if (d.checked) draw.symbolAt("checkmark", box.x + box.w / 2, box.y + box.h / 2, look.z(look.dialog.check_glyph), look.weight.bold, p.accent_fg, 1);
        draw.textMid(d.check_label, pad + checkBox() + look.space.md, d.check_y + checkH() / 2, inner - checkBox() - look.space.md, look.z(look.font.label), p.secondary, .regular);
    }
    if (d.field != null) {
        const f = u.Rect{ .x = pad, .y = d.input_y, .w = inner, .h = fieldH() };
        draw.fillRound(f, look.popup.ctlR(), p.background, 1);
        if (d.focus == null) draw.focusRing(f, look.popup.ctlR(), p) else draw.strokeRound(f, look.popup.ctlR(), p.text, look.alpha.border_focused, look.stroke.hairline);
        draw.textMid(d.problem, f.x, f.y + f.h + look.z(look.dialog.problem_h) * 0.6, inner, look.z(look.font.caption), p.danger, .regular);
    }
    for (d.btns.rects[0..d.btns.n], 0..) |r, i| {
        const role = d.buttons[i].role;
        const hot = d.hover == i;
        const rect = u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
        // One look for every full-size button: the default is solid, the rest quiet.
        const kind: draw.ButtonKind = switch (role) {
            .default => .primary,
            .danger => .danger,
            .normal => .normal,
        };
        const label = d.buttons[i].label;
        if (d.escButton() == i) {
            draw.button(rect, "", look.z(look.font.label), look.popup.ctlR(), kind, hot, p);
            const lw = draw.textWidth(label, look.z(look.font.label), .semibold);
            const x = r.x + (r.w - lw - escW()) / 2;
            draw.textMid(label, x, r.y + r.h / 2, lw + 4, look.z(look.font.label), p.text, .semibold);
            draw.textMid("esc", x + lw + look.z(look.dialog.esc_gap), r.y + r.h / 2, escW(), look.z(look.font.caption), p.tertiary, .regular);
        } else {
            const dim = role != .normal and d.whyNot().len > 0;
            draw.saveState();
            defer draw.restoreState();
            if (dim) draw.setAlpha(look.alpha.disabled);
            draw.button(rect, label, look.z(look.font.label), look.popup.ctlR(), kind, hot and !dim, p);
        }
    }
    if (d.focus) |f| if (f < d.controlN()) draw.focusRing(controlRect(d, f), if (d.control(f) == .button) look.popup.ctlR() else look.radius.glyph, p);
}

/// Where control `i` (Tab order) is drawn, in the card.
fn controlRect(d: *const Dialog, i: usize) u.Rect {
    const pad = lay.confirmPad();
    const box = checkBox();
    switch (d.control(i)) {
        .keep => |k| {
            const inner = d.view.getProperty(u.Rect, "bounds").w - 2 * pad;
            const y = d.list_y + look.space.md + @as(f64, @floatFromInt(k)) * listLine() - d.list_scroll;
            return .{ .x = pad + inner - look.space.md - box, .y = y + (listLine() - box) / 2, .w = box, .h = box };
        },
        .check => return .{ .x = pad, .y = d.check_y + (checkH() - box) / 2, .w = box, .h = box },
        .button => |k| {
            const r = d.btns.rects[k];
            return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
        },
    }
}

fn useControl(d: *Dialog, i: usize) void {
    switch (d.control(i)) {
        .keep => |k| d.keeps[k] = !d.keeps[k],
        .check => d.checked = !d.checked,
        .button => |k| return finishDialog(d.host, k),
    }
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Tab goes through the field, the check boxes and the buttons, and around.
fn moveFocus(d: *Dialog, back: bool) void {
    const n = d.controlN();
    if (n == 0) return;
    const next: ?usize = if (d.focus) |f|
        (if (back) (if (f > 0) f - 1 else null) else if (f + 1 < n) f + 1 else null)
    else if (back) n - 1 else 0;
    if (next == null) if (d.field) |f| {
        d.focus = null;
        d.view.msgSend(void, "setNeedsDisplay:", .{true});
        _ = d.host.ns.msgSend(bool, "makeFirstResponder:", .{f.value});
        return;
    };
    const f = next orelse if (back) n - 1 else 0;
    d.focus = f;
    if (d.field != null) _ = d.host.ns.msgSend(bool, "makeFirstResponder:", .{d.view.value});
    if (d.control(f) == .keep) {
        const y = @as(f64, @floatFromInt(f)) * listLine();
        d.list_scroll = std.math.clamp(d.list_scroll, @max(0, y + listLine() + 2 * look.space.md - d.list_h), y);
    }
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
    var b: [300]u8 = undefined;
    a11y.announce(d.host.ns, switch (d.control(f)) {
        .keep => |k| std.fmt.bufPrint(&b, "Keep {s}, check box, {s}", .{ d.list[k], if (d.keeps[k]) "checked" else "not checked" }) catch "",
        .check => std.fmt.bufPrint(&b, "{s}, check box, {s}", .{ d.check_label, if (d.checked) "checked" else "not checked" }) catch "",
        .button => |k| std.fmt.bufPrint(&b, "{s}, button", .{d.buttons[k].label}) catch "",
    }, true);
}

fn dialogButtonAt(d: *Dialog, p: u.Point) ?usize {
    return lay.buttonAt(d.btns, .{ .x = p.x, .y = p.y });
}

fn dialogDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dialogOf(self) orelse return;
    const pt = pointerOf(self, ev);
    if (dialogButtonAt(d, pt)) |i| return finishDialog(d.host, i);
    if (d.keep_list and pt.y >= d.list_y and pt.y < d.list_y + d.list_h) {
        const row: usize = @intFromFloat(@max(0, @floor((pt.y - d.list_y - look.space.md + d.list_scroll) / listLine())));
        if (row < d.list.len and row < max_keeps) {
            d.keeps[row] = !d.keeps[row];
            u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
        }
        return;
    }
    if (d.check_label.len > 0 and pt.y >= d.check_y and pt.y < d.check_y + checkH() and pt.x >= lay.confirmPad()) {
        d.checked = !d.checked;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn dialogMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dialogOf(self) orelse return;
    const i = dialogButtonAt(d, pointerOf(self, ev));
    if (i != d.hover) {
        d.hover = i;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn dialogScroll(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dialogOf(self) orelse return;
    if (d.list.len == 0) return;
    const total = @as(f64, @floatFromInt(d.list.len)) * listLine() + 2 * look.space.md;
    d.list_scroll = std.math.clamp(d.list_scroll - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, @max(0, total - d.list_h));
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn dialogKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const d = dialogOf(self) orelse return;
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        53 => finishDialog(d.host, cancelled),
        36, 76, 49 => |code| if (d.focus) |f| useControl(d, f) else if (code != 49) if (defaultButton(d)) |i| finishDialog(d.host, i),
        48 => moveFocus(d, u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0),
        else => {},
    }
}

/// New text clears the reason the action did not run.
fn dialogTyped(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const win = u.obj(note).getProperty(objc.Object, "object").getProperty(u.Id, "window");
    if (win == null) return;
    const d = (hostFor(u.obj(win)) orelse return).dialog orelse return;
    d.problem = "";
    d.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// Return, Escape and Tab in the text field.
fn dialogCommand(_: u.Id, _: u.Sel, control: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const win = u.obj(control).getProperty(u.Id, "window");
    if (win == null) return false;
    const h = hostFor(u.obj(win)) orelse return false;
    const d = h.dialog orelse return false;
    const name = std.mem.span(u.objc.c.sel_getName(sel));
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        finishDialog(h, cancelled);
        return true;
    }
    if (std.mem.eql(u8, name, "insertTab:") or std.mem.eql(u8, name, "insertBacktab:")) {
        moveFocus(d, name[6] == 'B');
        return true;
    }
    if (std.mem.eql(u8, name, "insertNewline:")) {
        // Return picks the default button, else the last one (the action of a prompt).
        finishDialog(h, defaultButton(d) orelse (if (d.buttons.len > 0) d.buttons.len - 1 else cancelled));
        return true;
    }
    return false;
}

/// A one line prompt: `OK` returns the text. `cb(ctx, text)` runs with null when cancelled.
pub const PromptFn = *const fn (ctx: ?*anyopaque, text: ?[]const u8) void;

const PromptCtx = struct { ctx: ?*anyopaque, cb: PromptFn };

fn promptAdapter(c: ?*anyopaque, button: usize, text: []const u8) void {
    const p: *PromptCtx = @ptrCast(@alignCast(c.?));
    const cb = p.cb;
    const ctx = p.ctx;
    gpa.destroy(p);
    cb(ctx, if (button == 1) text else null);
}

pub fn prompt(ns: objc.Object, title: []const u8, body: []const u8, initial: []const u8, ctx: ?*anyopaque, cb: PromptFn) void {
    const p = gpa.create(PromptCtx) catch return;
    p.* = .{ .ctx = ctx, .cb = cb };
    dialog(ns, .{ .title = title, .body = body, .input = initial, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = "OK", .role = .default } } }, p, promptAdapter);
}

// Popover and modal: The reference design's panel chrome around a view the caller draws

pub const CloseFn = *const fn (ctx: ?*anyopaque) void;

const Pop = struct {
    host: *Host,
    scrim: objc.Object,
    chrome: objc.Object,
    content: objc.Object,
    ctx: ?*anyopaque,
    on_close: ?CloseFn,
    /// The control that opened it, in host coordinates.
    opener: ?lay.Rect = null,
};

/// Names the control a popover belongs to, so that a click on it closes the popover and does not open it again.
pub fn setOpener(ns: objc.Object, r: lay.Rect) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) if (h.pop) |p| {
        p.opener = r;
    };
}

/// Puts `content` (a view the caller made, flipped, sized by this call) in a panel at `rect` (host
/// coordinates). `modal` dims the window by 35 percent. A click outside closes it. The content gets the
/// keyboard; it calls `closePopover` itself on Escape. One at a time.
pub fn showPopover(ns: objc.Object, content: objc.Object, rect: lay.Rect, modal: bool, ctx: ?*anyopaque, on_close: ?CloseFn) bool {
    const h = hostFor(ns) orelse return false;
    hideTip(h);
    closePop(h);
    const p = gpa.create(Pop) catch return false;
    p.* = .{ .host = h, .scrim = undefined, .chrome = undefined, .content = content, .ctx = ctx, .on_close = on_close };
    p.scrim = makeScrim(h, .pop, if (modal) look.alpha.scrim else 0);
    p.chrome = chrome_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = rect.x, .y = rect.y, .w = rect.w, .h = rect.h }});
    p.chrome.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(p))));
    content.msgSend(void, "setFrame:", .{u.Rect{ .x = 0, .y = 0, .w = rect.w, .h = rect.h }});
    p.chrome.msgSend(void, "addSubview:", .{content.value});
    h.view.msgSend(void, "addSubview:", .{p.chrome.value});
    floatShadow(p.chrome);
    h.pop = p;
    fadeIn(p.chrome, quick_in);
    _ = h.ns.msgSend(bool, "makeFirstResponder:", .{content.value});
    return true;
}

fn chromeDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    panelBackground(u.obj(self).getProperty(u.Rect, "bounds"), look.popup.cardR());
}

pub fn closePopover(ns: objc.Object) void {
    for (hosts.items) |h| if (h.ns.value == ns.value) closePop(h);
}

fn closePop(h: *Host) void {
    if (h.pop) |p| destroyPop(p, true);
}

/// `refocus` false is the window-closing path (`forget`): `on_close` still runs once, so the caller releases its content.
fn destroyPop(p: *Pop, refocus: bool) void {
    const h = p.host;
    h.pop = null;
    freeScrim(p.scrim);
    p.chrome.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    // The content stays inside the panel while it fades; the panel takes it along when it goes.
    fadeOutRemove(p.chrome);
    const cb = p.on_close;
    const ctx = p.ctx;
    gpa.destroy(p);
    if (refocus) focusBack(h);
    if (cb) |f| f(ctx);
}

pub fn menuOpen(ns: objc.Object) bool {
    for (hosts.items) |h| if (h.ns.value == ns.value) return h.menu != null;
    return false;
}

/// A menu, dialog or popover holds the keyboard of this window.
pub fn isOpen(ns: objc.Object) bool {
    for (hosts.items) |h| if (h.ns.value == ns.value) return h.menu != null or h.dialog != null or h.pop != null;
    return false;
}

/// What is open over the window: "menu", "dialog", "popover" or "none" (E2E state query).
pub fn kindOf(ns: objc.Object) []const u8 {
    for (hosts.items) |h| if (h.ns.value == ns.value) {
        if (h.menu != null) return "menu";
        if (h.dialog != null) return "dialog";
        if (h.pop != null) return "popover";
    };
    return "none";
}

pub fn popoverOpen(ns: objc.Object) bool {
    for (hosts.items) |h| if (h.ns.value == ns.value) return h.pop != null;
    return false;
}

// Popup button: the settings window's replacement for NSPopUpButton

const PopBtn = struct { labels: []const []const u8, selected: usize, ctx: ?*anyopaque, on_pick: *const fn (ctx: ?*anyopaque, index: usize) void, hover: bool = false };

fn popbtnOf(self: u.Id) ?*PopBtn {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

pub fn popupSelect(v: objc.Object, index: usize) void {
    if (popbtnOf(v.value)) |st| {
        st.selected = index;
        v.msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn popbtnDraw(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const st = popbtnOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pal();
    draw.fillRound(b, look.popup.ctlR(), if (st.hover) p.surface_hover else p.surface_raised, 1);
    draw.strokeRound(b, look.popup.ctlR(), p.text, look.alpha.border, look.stroke.hairline);
    const label = if (st.selected < st.labels.len) st.labels[st.selected] else "";
    draw.textMid(label, look.space.lg, b.h / 2, b.w - 2 * look.space.lg - 14, look.z(look.font.label), p.text, .regular);
    draw.symbolAt("chevron.up.chevron.down", b.w - look.space.lg - 3, b.h / 2, look.z(look.font.caption - 1), look.weight.medium, p.secondary, 1);
}

fn popbtnEnter(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (popbtnOf(self)) |st| {
        st.hover = true;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn popbtnExit(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (popbtnOf(self)) |st| {
        st.hover = false;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn popbtnPicked(c: ?*anyopaque, tag: i64) void {
    const v = u.obj(@ptrCast(@alignCast(c.?)));
    const st = popbtnOf(v.value) orelse return;
    st.selected = @intCast(tag);
    v.msgSend(void, "setNeedsDisplay:", .{true});
    st.on_pick(st.ctx, st.selected);
}

fn popbtnDown(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const st = popbtnOf(self) orelse return;
    const v = u.obj(self);
    const win = v.getProperty(u.Id, "window");
    if (win == null) return;
    var items: [32]Item = undefined;
    const n = @min(st.labels.len, items.len);
    for (st.labels[0..n], 0..) |l, i| items[i] = .{ .title = l, .tag = @intCast(i), .checked = i == st.selected };
    const b = v.getProperty(u.Rect, "bounds");
    showMenuWide(u.obj(win), v, b, false, b.w / look.scale, items[0..n], self, popbtnPicked);
}

// VoiceOver for the menu and the dialog: the same rows the eye sees, as elements.

fn menuAxChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const l = levelOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [max_items]lay.MenuItem = undefined;
    const li = layoutItems(l.items, &buf);
    const specs = a.alloc(a11y.Spec, li.len) catch return null;
    var n: usize = 0;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    for (l.items[0..li.len], 0..) |it, i| {
        if (it.rule) continue;
        specs[n] = .{
            .role = if (it.header) a11y.roles.heading else a11y.roles.menu_item,
            .label = itemWords(a.alloc(u8, 400) catch return null, it),
            .rect = .{ .x = 0, .y = lay.menuItemTop(li, i) - l.scroll, .w = b.w, .h = lay.menuItemH(li[i]) },
            .enabled = it.enabled and !it.header,
            .selected = l.selected == i,
            .ident = if (it.header) "" else std.fmt.allocPrint(a, "menu:{x}.{d}.{d}", .{ @intFromPtr(l.menu.host.ns.value), l.idx, i }) catch "",
        };
        n += 1;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

fn itemWords(buf: []u8, it: Item) []const u8 {
    return a11y_text.menuItemLabel(buf, it.title, it.checked, it.children.len > 0, it.key, it.note);
}

/// The window an element's identifier names: two windows can each have a menu or a dialog.
fn hostOfIdent(hex: []const u8) ?*Host {
    const p = std.fmt.parseInt(usize, hex, 16) catch return null;
    return for (hosts.items) |h| {
        if (@intFromPtr(h.ns.value) == p) break h;
    } else null;
}

fn menuAxPress(rest: []const u8) void {
    var it = std.mem.splitScalar(u8, rest, '.');
    const m = (hostOfIdent(it.first()) orelse return).menu orelse return;
    const k = std.fmt.parseInt(usize, it.next() orelse return, 10) catch return;
    const i = std.fmt.parseInt(usize, it.next() orelse return, 10) catch return;
    if (k < m.n) menuChoose(&m.levels[k], i, true);
}

fn dialogAxLabel(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const d = dialogOf(self) orelse return null;
    var b: [400]u8 = undefined;
    return u.strn(a11y_text.dialogLabel(&b, d.title, d.body)).value;
}

fn dialogAxChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const d = dialogOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const specs = a.alloc(a11y.Spec, d.controlN()) catch return null;
    for (specs, 0..) |*sp, i| {
        sp.* = .{ .role = a11y.roles.button, .label = "", .rect = controlRect(d, i), .selected = d.focus == i, .ident = std.fmt.allocPrint(a, "dlg:{x}.{d}", .{ @intFromPtr(d.host.ns.value), i }) catch "" };
        switch (d.control(i)) {
            .keep => |k| {
                sp.role = a11y.roles.checkbox;
                sp.label = std.fmt.allocPrint(a, "Keep {s}", .{d.list[k]}) catch "";
                sp.checked = d.keeps[k];
            },
            .check => {
                sp.role = a11y.roles.checkbox;
                sp.label = d.check_label;
                sp.checked = d.checked;
            },
            .button => |k| sp.label = d.buttons[k].label,
        }
    }
    const arr = a11y.elements(u.obj(self), specs);
    // The text field is a real view; without it here VoiceOver could not reach it.
    if (d.field) |f| u.obj(arr).msgSend(void, "insertObject:atIndex:", .{ f.value, @as(u64, 0) });
    return arr;
}

fn dialogAxPress(rest: []const u8) void {
    const dot = std.mem.indexOfScalar(u8, rest, '.') orelse return;
    const i = std.fmt.parseInt(usize, rest[dot + 1 ..], 10) catch return;
    const d = (hostOfIdent(rest[0..dot]) orelse return).dialog orelse return;
    if (i < d.controlN()) useControl(d, i);
}
