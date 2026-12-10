//! The overlay kit: MeowTerm's own tooltip, context menu, confirm and alert dialog, popover, modal and
//! popup button. Everything is drawn inside the window, with the look.zig tokens and the reference design's styling
//! (OptionsMenu.swift, Panel.swift, HistoryModal.swift): the panel fill with a hairline border, radius 12,
//! the one floating shadow (black 35 percent, blur 18, down 8), a 0.15 s fade in, menus 280 wide with 28
//! point rows, the dim at black 35 percent. No NSAlert, NSMenu, NSPopover or system tooltip is used.
//! Geometry and hit testing are pure and tested in overlay_layout.zig.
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

fn fadeIn(v: objc.Object) void {
    if (reduceMotion()) return;
    v.msgSend(void, "setAlphaValue:", .{@as(f64, 0)});
    const ctx = u.cls("NSAnimationContext");
    ctx.msgSend(void, "beginGrouping", .{});
    ctx.msgSend(objc.Object, "currentContext", .{}).msgSend(void, "setDuration:", .{@as(f64, 0.15)});
    v.msgSend(objc.Object, "animator", .{}).msgSend(void, "setAlphaValue:", .{@as(f64, 1)});
    ctx.msgSend(void, "endGrouping", .{});
}

/// the reference design fades overlays out as well as in (`Motion.fade`, 0.15 s). The view is kept for the fade and
/// removed afterwards; its owner has already cleared `mt_ptr`, so nothing draws or reacts meanwhile.
/// Under Reduce Motion the view goes at once.
/// Takes over the caller's +1 (every caller holds the `alloc` reference of the view and drops its pointer): the fade
/// path releases it in `fadeDone`, the Reduce Motion path autoreleases it, because the caller can be an event handler of
/// the view itself (a click on a menu row, Escape in a popover).
pub fn fadeOutRemove(v: objc.Object) void {
    fadeOut(v, reduceMotion());
}

/// `reduce` is decided by the caller when it must act on the same answer (`freeScrim`).
fn fadeOut(v: objc.Object, reduce: bool) void {
    if (reduce) {
        v.msgSend(void, "removeFromSuperview", .{});
        return v.msgSend(void, "autorelease", .{});
    }
    const ctx = u.cls("NSAnimationContext");
    ctx.msgSend(void, "beginGrouping", .{});
    ctx.msgSend(objc.Object, "currentContext", .{}).msgSend(void, "setDuration:", .{@as(f64, 0.15)});
    v.msgSend(objc.Object, "animator", .{}).msgSend(void, "setAlphaValue:", .{@as(f64, 0)});
    ctx.msgSend(void, "endGrouping", .{});
    u.onMainAfter(170, v.value, fadeDone);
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

/// Elevation E2: black 38 percent (14 on a light theme), blur 24, 10 down.
fn floatShadow(v: objc.Object) void {
    v.msgSend(void, "setWantsLayer:", .{true});
    const layer = v.getProperty(objc.Object, "layer");
    layer.msgSend(void, "setMasksToBounds:", .{false});
    layer.msgSend(void, "setShadowOpacity:", .{look.popup.shadowOpacity(pal().is_light)});
    layer.msgSend(void, "setShadowRadius:", .{look.popup.shadowRadius()});
    layer.msgSend(void, "setShadowOffset:", .{u.Size{ .w = 0, .h = -look.popup.shadowDy() }});
    layer.msgSend(void, "setShadowColor:", .{u.nsColor(0, 0, 0, 1).getProperty(?*anyopaque, "CGColor")});
}

fn panelBackground(r: u.Rect, radius: f64) void {
    const p = pal();
    draw.fillRound(r, radius, p.surface_raised, 1);
    draw.strokeRound(r, radius, p.text, look.popup.edge(), look.stroke.hairline);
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
    // A panel or dialog still open keeps the keyboard.
    if (h.pop != null or h.dialog != null) return;
    wnd.focusFor(h.ns.value);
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
    if (dim > 0) fadeIn(v);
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
        fadeOut(v, false);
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

/// Set by the history panel: a click here must not reach the control under it after the click closed
/// the panel, or the control would open it again.
pub var keep_closed: ?*const fn (win: u.Id, p: u.Point) bool = null;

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
    if (keep_closed) |f| {
        const loc = u.obj(ev).getProperty(u.Point, "locationInWindow");
        if (f(win, loc)) return;
    }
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
    fadeIn(v);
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
    const tip_r = if (look.popup.flat) look.popup.ctlR() else look.radius.chip;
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
    fadeIn(v);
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
    // Near black on every theme, like the notch: a fixed object.
    const fill = theme.Color.rgb(0x0a, 0x0c, 0x0f);
    draw.fillRound(body, look.z(look.popup.cardR()), fill, 0.98);
    draw.strokeRound(body, look.z(look.popup.cardR()), theme.Color.rgb(0xff, 0xff, 0xff), look.popup.whiteEdge(0.10), look.stroke.hairline);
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
    draw.col(fill, 0.98).msgSend(void, "setFill", .{});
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
    /// the reference design `OptionItem.tint`: the title in this colour (a group's colour in "Add Tab to Group").
    tint: ?@import("theme.zig").Color = null,
    /// the reference design `OptionItem.glyph`: an SF Symbol name before the title ("plus" on New Group). A string literal.
    glyph: [:0]const u8 = "",
};

pub const PickFn = *const fn (ctx: ?*anyopaque, tag: i64) void;

const Menu = struct {
    host: *Host,
    view: objc.Object,
    scrim: objc.Object,
    arena: std.heap.ArenaAllocator,
    root: []const Item,
    path: [4]usize = undefined,
    depth: usize = 0,
    selected: ?usize = null,
    hover_back: bool = false,
    scroll: f64 = 0,
    anchor: u.Point,
    ctx: ?*anyopaque,
    on_pick: PickFn,
    back_selected: bool = false,
    /// When the menu opened (ms), for the corner marks that grow in (M8).
    opened_ms: i64 = 0,
};

extern fn CFAbsoluteTimeGetCurrent() f64;

fn nowMs() i64 {
    return @intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0);
}

const MarkTick = struct { host: *Host, menu: *Menu, opened_ms: i64 };

fn markTick(ctx: ?*anyopaque) callconv(.c) void {
    const t: *MarkTick = @ptrCast(@alignCast(ctx.?));
    var alive = false;
    for (hosts.items) |h| if (h == t.host) {
        alive = true;
    };
    // opened_ms tells this menu from a later one the allocator put at the same address.
    if (!alive or t.host.menu != t.menu or t.menu.opened_ms != t.opened_ms) return gpa.destroy(t);
    t.menu.view.msgSend(void, "setNeedsDisplay:", .{true});
    if (nowMs() - t.menu.opened_ms < lay.mark_ms) {
        u.onMainAfter(16, t, markTick);
    } else gpa.destroy(t);
}

fn dupeItems(a: std.mem.Allocator, src: []const Item) ![]const Item {
    const out = try a.alloc(Item, src.len);
    for (src, 0..) |it, i| {
        out[i] = it;
        out[i].title = try a.dupe(u8, it.title);
        out[i].key = try a.dupe(u8, it.key);
        out[i].children = try dupeItems(a, it.children);
    }
    return out;
}

fn menuItems(m: *const Menu) []const Item {
    var cur = m.root;
    for (m.path[0..m.depth]) |i| cur = cur[i].children;
    return cur;
}

const max_items = 96;

fn layoutItems(items: []const Item, buf: *[max_items]lay.MenuItem) []lay.MenuItem {
    const n = @min(items.len, max_items);
    for (items[0..n], 0..) |it, i| buf[i] = .{ .title = it.title, .rule = it.rule, .enabled = it.enabled, .checked = it.checked, .destructive = it.destructive, .has_children = it.children.len > 0, .key = it.key };
    return buf[0..n];
}

/// Opens a context menu with its top left at `p` (a point of `view`). One menu at a time; an open one is replaced.
/// Items are copied. `on_pick` runs once with the item's tag, after the menu has closed.
pub fn showMenu(ns: objc.Object, view: objc.Object, p: u.Point, items: []const Item, ctx: ?*anyopaque, on_pick: PickFn) void {
    const h = hostFor(ns) orelse return;
    hideTip(h);
    closeMenu(h);
    const m = gpa.create(Menu) catch return;
    m.* = .{ .host = h, .view = undefined, .scrim = undefined, .arena = std.heap.ArenaAllocator.init(gpa), .root = &.{}, .anchor = toHost(h, view, p), .ctx = ctx, .on_pick = on_pick };
    m.root = dupeItems(m.arena.allocator(), items) catch {
        m.arena.deinit();
        gpa.destroy(m);
        return;
    };
    m.scrim = makeScrim(h, .menu, 0);
    m.view = menu_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = lay.menu_w, .h = 40 }});
    m.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(m))));
    h.view.msgSend(void, "addSubview:", .{m.view.value});
    floatShadow(m.view);
    addTracking(m.view, m.view.value);
    h.menu = m;
    placeMenu(m);
    fadeIn(m.view);
    m.opened_ms = nowMs();
    if (!reduceMotion()) if (gpa.create(MarkTick)) |t| {
        t.* = .{ .host = h, .menu = m, .opened_ms = m.opened_ms };
        u.onMainAfter(16, t, markTick);
    } else |_| {};
    _ = h.ns.msgSend(bool, "makeFirstResponder:", .{m.view.value});
}

fn placeMenu(m: *Menu) void {
    var buf: [max_items]lay.MenuItem = undefined;
    const li = layoutItems(menuItems(m), &buf);
    const sz = lay.menuSize(li, m.depth > 0);
    const r = lay.fit(.{ .x = m.anchor.x, .y = m.anchor.y }, sz.w, sz.h, hostBounds(m.host));
    m.view.msgSend(void, "setFrame:", .{u.Rect{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }});
    m.view.msgSend(void, "setNeedsDisplay:", .{true});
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
    m.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    fadeOutRemove(m.view);
    m.arena.deinit();
    gpa.destroy(m);
    if (refocus) focusBack(h);
}

fn menuOf(self: u.Id) ?*Menu {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn menuDraw(self: u.Id, sel: u.Sel, dirty: u.Rect) callconv(.c) void {
    menuBody(self, sel, dirty);
    // The accent corner marks sit on the panel's edge, outside the clip of the rows.
    const m = menuOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.cornerMarks(b, look.radius.panel, pal().accent, lay.markProgress(nowMs() - m.opened_ms, reduceMotion()));
}

fn menuBody(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const m = menuOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pal();
    panelBackground(b, look.popup.menuR());
    draw.saveState();
    draw.clipRound(b, look.popup.menuR());
    defer draw.restoreState();
    const items = menuItems(m);
    const gutter = m.depth > 0 or blk: {
        for (items) |it| if (it.checked) break :blk true;
        break :blk false;
    };
    var y: f64 = lay.menu_pad - m.scroll;
    const x0 = lay.menu_pad;
    const w = b.w - 2 * lay.menu_pad;
    if (m.depth > 0) {
        if (m.back_selected) draw.fillRound(.{ .x = x0, .y = y, .w = w, .h = lay.menu_row }, look.popup.ctlR(), p.accent, look.alpha.row_hover_window);
        draw.symbolAt("chevron.left", x0 + look.space.sm + 7, y + lay.menu_row / 2, look.z(look.font.caption), look.weight.medium, p.secondary, 1);
        draw.textMid("Back", x0 + look.space.sm + 20, y + lay.menu_row / 2, w - 40, look.z(look.font.label), p.secondary, .regular);
        y += lay.menu_row;
    }
    for (items[0..@min(items.len, max_items)], 0..) |it, i| {
        if (it.rule) {
            draw.fillRect(.{ .x = x0, .y = y + look.space.xs, .w = w, .h = look.stroke.hairline }, p.text, look.alpha.border);
            y += lay.rule_h;
            continue;
        }
        if (m.selected == i) draw.fillRound(.{ .x = x0, .y = y, .w = w, .h = lay.menu_row }, look.popup.ctlR(), p.accent, look.alpha.row_hover_window);
        const color = if (!it.enabled) p.tertiary else if (it.destructive) p.danger else it.tint orelse p.text;
        const cy = y + lay.menu_row / 2;
        var tx = x0 + look.space.sm;
        if (gutter) {
            if (it.checked) draw.symbolAt("checkmark", tx + 7, cy, look.z(look.font.caption), look.weight.medium, color, 1);
            tx += 20;
        }
        if (it.glyph.len > 0) {
            // the reference design `OptionsMenu.swift:350`: the glyph is secondary; a danger or tinted row keeps its colour.
            draw.symbolAt(it.glyph, tx + 7, cy, look.z(look.font.caption), look.weight.medium, if (!it.enabled or it.destructive or it.tint != null) color else p.secondary, 1);
            tx += 20;
        }
        var right = x0 + w - look.space.sm;
        if (it.children.len > 0) {
            draw.symbolAt("chevron.right", right - 5, cy, look.z(look.font.caption), look.weight.medium, p.secondary, 1);
            right -= 16;
        }
        if (it.key.len > 0) {
            const kw = draw.textWidth(it.key, look.z(look.font.caption), .regular);
            draw.textMid(it.key, right - kw, cy, kw + 2, look.z(look.font.caption), p.tertiary, .regular);
            right -= kw + look.space.lg;
        }
        draw.textMid(it.title, tx, cy, right - tx, look.z(look.font.label), color, .regular);
        y += lay.menu_row;
    }
}

fn menuHitAt(m: *Menu, y: f64) lay.MenuHit {
    var buf: [max_items]lay.MenuItem = undefined;
    return lay.menuHit(layoutItems(menuItems(m), &buf), m.depth > 0, y + m.scroll);
}

fn menuMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const m = menuOf(self) orelse return;
    const p = pointerOf(self, ev);
    const hit = menuHitAt(m, p.y);
    const old_sel = m.selected;
    const old_back = m.back_selected;
    m.back_selected = false;
    switch (hit) {
        .none => m.selected = null,
        .back => {
            m.selected = null;
            m.back_selected = true;
        },
        .item => |i| m.selected = i,
    }
    if (old_sel != m.selected or old_back != m.back_selected) u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn menuDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const m = menuOf(self) orelse return;
    switch (menuHitAt(m, pointerOf(self, ev).y)) {
        .none => {},
        .back => menuBack(m),
        .item => |i| menuChoose(m, i),
    }
}

fn menuBack(m: *Menu) void {
    if (m.depth == 0) return;
    m.depth -= 1;
    m.selected = null;
    m.scroll = 0;
    placeMenu(m);
}

fn menuChoose(m: *Menu, i: usize) void {
    const items = menuItems(m);
    if (i >= items.len or !items[i].enabled or items[i].rule) return;
    if (items[i].children.len > 0) {
        if (m.depth >= m.path.len) return;
        m.path[m.depth] = i;
        m.depth += 1;
        m.selected = null;
        m.scroll = 0;
        placeMenu(m);
        return;
    }
    const cb = m.on_pick;
    const ctx = m.ctx;
    const tag = items[i].tag;
    const h = m.host;
    closeMenu(h);
    cb(ctx, tag);
}

fn menuScroll(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const m = menuOf(self) orelse return;
    var buf: [max_items]lay.MenuItem = undefined;
    const total = lay.menuHeight(layoutItems(menuItems(m), &buf), m.depth > 0);
    const view_h = u.obj(self).getProperty(u.Rect, "bounds").h;
    const max_scroll = @max(0, total - view_h);
    m.scroll = std.math.clamp(m.scroll - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, max_scroll);
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn menuKey(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const m = menuOf(self) orelse return;
    const code = u.obj(ev).getProperty(u16, "keyCode");
    var buf: [max_items]lay.MenuItem = undefined;
    const li = layoutItems(menuItems(m), &buf);
    switch (code) {
        53 => closeMenu(m.host), // escape
        123 => if (m.depth == 0) closeMenu(m.host) else menuBack(m), // left
        124, 36, 76, 49 => if (m.selected) |i| menuChoose(m, i), // right, return, enter, space
        125, 126, 48 => {
            const shift = u.obj(ev).getProperty(u64, "modifierFlags") & (1 << 17) != 0;
            const dir: i32 = if (code == 126 or (code == 48 and shift)) -1 else 1;
            m.selected = lay.menuNext(li, m.selected, dir);
            m.back_selected = false;
            u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
        },
        else => {
            const chars = u.obj(ev).msgSend(u.Id, "charactersIgnoringModifiers", .{});
            if (chars != null) {
                const s = u.utf8(u.obj(chars));
                if (s.len > 0) if (lay.menuTypeSelect(li, s[0])) |i| {
                    m.selected = i;
                    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
                    return;
                };
            }
            closeMenu(m.host);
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
    /// 0 picks 400, or 520 with a list.
    width: f64 = 0,
    /// A check box under the body; the callback's text is "apply" when it is ticked.
    checkbox: []const u8 = "",
    /// Each line of `list` has its own "Keep" check box (at most `max_keeps`); the callback's text is the numbers of the
    /// lines left ticked, each followed by a comma ("0,2,"). Nothing is ticked at first.
    keep_list: bool = false,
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
};

fn dialogTitleH() f64 {
    return look.z(look.dialog.title_h);
}
const dialog_gap: f64 = look.dialog.gap;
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
    if (h.dialog) |d| finishDialog(h, if (d.buttons.len > 0) cancelled else cancelled);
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

    const width = if (o.width > 0) o.width else if (o.list.len > 0) lay.confirm_w else look.dialog.width;
    const inner = width - 2 * lay.confirm_pad;
    var y: f64 = lay.confirm_pad + dialogTitleH();
    d.body_h = draw.textHeight(d.body, inner, look.z(look.font.label), .regular);
    if (d.body_h > 0) {
        y += look.dialog.title_gap;
        d.body_y = y;
        y += d.body_h;
    }
    if (ls.len > 0) {
        y += dialog_gap;
        d.list_y = y;
        d.list_h = @min(look.z(look.dialog.list_max_h), @as(f64, @floatFromInt(ls.len)) * listLine() + 2 * look.space.md);
        y += d.list_h;
    }
    if (o.input != null) {
        y += dialog_gap;
        d.input_y = y;
        y += look.dialog.field_h;
    }
    if (o.checkbox.len > 0) {
        d.check_label = a.dupe(u8, o.checkbox) catch "";
        y += dialog_gap;
        d.check_y = y;
        y += checkH();
    }
    y += look.dialog.buttons_gap;
    d.btn_y = y;
    y += lay.button_h + lay.confirm_pad;

    const hb = hostBounds(h);
    const card = lay.centered(width, y, hb);
    d.scrim = makeScrim(h, .dialog, look.alpha.scrim);
    d.view = dialog_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = card.x, .y = card.y, .w = card.w, .h = card.h }});
    d.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(d))));
    var widths: [lay.max_buttons]f64 = undefined;
    const nb = @min(bs.len, lay.max_buttons);
    for (bs[0..nb], 0..) |b, i| widths[i] = draw.textWidth(b.label, look.z(look.font.body), .medium);
    d.btns = lay.buttonRow(.{ .x = 0, .y = 0, .w = card.w, .h = card.h }, d.btn_y, widths[0..nb]);
    h.view.msgSend(void, "addSubview:", .{d.view.value});
    floatShadow(d.view);
    addTracking(d.view, d.view.value);
    h.dialog = d;
    if (o.input) |initial| {
        const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = lay.confirm_pad, .y = d.input_y, .w = inner, .h = 28 }});
        f.msgSend(void, "setStringValue:", .{u.strn(initial).value});
        f.msgSend(void, "setPlaceholderString:", .{u.strn(o.placeholder).value});
        f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{look.z(look.font.label)}).value});
        f.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
        f.msgSend(void, "setBackgroundColor:", .{draw.col(pal().background, 1).value});
        f.msgSend(void, "setDrawsBackground:", .{true});
        f.msgSend(void, "setBezeled:", .{false});
        f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
        f.msgSend(void, "setDelegate:", .{dlg_delegate.?.value});
        d.view.msgSend(void, "addSubview:", .{f.value});
        f.msgSend(void, "release", .{}); // the dialog view owns the field; `d.field` is a borrowed pointer
        d.field = f;
    }
    fadeIn(d.view);
    if (d.field) |f| {
        _ = h.ns.msgSend(bool, "makeFirstResponder:", .{f.value});
        // The field editor now holds the text: select it all, like a rename.
        const fr = h.ns.getProperty(objc.Object, "firstResponder");
        fr.msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
    } else _ = h.ns.msgSend(bool, "makeFirstResponder:", .{d.view.value});
}

/// A one button notice.
pub fn alert(ns: objc.Object, title: []const u8, body: []const u8) void {
    dialog(ns, .{ .title = title, .body = body, .buttons = &.{.{ .label = "OK", .role = .default }} }, null, noopDialog);
}

fn noopDialog(_: ?*anyopaque, _: usize, _: []const u8) void {}

/// The common yes or no: Cancel at the left, `action` at the right. `cb(ctx, true)` when chosen.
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
    // The self test driver (src/testing/selftest.zig) answers every question for itself; real use leaves this null.
    if (confirm_flag.auto_answer) |answer| {
        if (answer) on_yes(ctx) else if (on_no) |f| f(ctx);
        return;
    }
    const y = gpa.create(YesCtx) catch return;
    y.* = .{ .ctx = ctx, .on_yes = on_yes, .on_no = on_no };
    dialog(ns, .{ .title = title, .body = body, .buttons = &.{ .{ .label = "Cancel" }, .{ .label = action, .role = if (danger) .danger else .default } } }, y, yesAdapter);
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

/// Return picks the default button; with only a danger action, the first quiet one (Cancel).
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
    const inner = b.w - 2 * lay.confirm_pad;
    draw.textMid(d.title, lay.confirm_pad, lay.confirm_pad + dialogTitleH() / 2, inner, look.z(look.font.title2), p.text, .rounded_semibold);
    draw.textWrapped(d.body, .{ .x = lay.confirm_pad, .y = d.body_y, .w = inner, .h = d.body_h + 4 }, look.z(look.font.label), p.secondary, .regular);
    if (d.list.len > 0) {
        const well = u.Rect{ .x = lay.confirm_pad, .y = d.list_y, .w = inner, .h = d.list_h };
        draw.fillRound(well, look.radius.chip, p.background, 1);
        draw.strokeRound(well, look.radius.chip, p.text, look.alpha.border, look.stroke.hairline);
        draw.saveState();
        draw.clipRound(well, look.radius.chip);
        for (d.list, 0..) |line, i| {
            const y = d.list_y + look.space.md + @as(f64, @floatFromInt(i)) * listLine() - d.list_scroll;
            if (y + listLine() < d.list_y or y > d.list_y + d.list_h) continue;
            if (d.keep_list and i < max_keeps) {
                // A box and the word Keep at the line's end: ticked, the agent stays open.
                const box = u.Rect{ .x = lay.confirm_pad + inner - look.space.md - checkBox(), .y = y + (listLine() - checkBox()) / 2, .w = checkBox(), .h = checkBox() };
                if (d.keeps[i]) draw.fillRound(box, look.radius.glyph, p.accent, 1) else draw.strokeRound(box, look.radius.glyph, p.text, look.alpha.border_focused, look.stroke.hairline);
                if (d.keeps[i]) draw.symbolAt("checkmark", box.x + box.w / 2, box.y + box.h / 2, look.z(look.dialog.check_glyph), look.weight.bold, p.accent_fg, 1);
                const kw = draw.textWidth("Keep", look.z(look.font.caption), .regular);
                draw.textMid("Keep", box.x - look.space.md - kw, y + listLine() / 2, kw + 2, look.z(look.font.caption), p.secondary, .regular);
                draw.textMid(line, lay.confirm_pad + look.space.md, y + listLine() / 2, inner - 4 * look.space.md - checkBox() - kw, look.z(look.font.caption), p.text, .regular);
                continue;
            }
            draw.textMid(line, lay.confirm_pad + look.space.md, y + listLine() / 2, inner - 2 * look.space.md, look.z(look.font.caption), p.text, .regular);
        }
        draw.restoreState();
    }
    if (d.check_label.len > 0) {
        const box = u.Rect{ .x = lay.confirm_pad, .y = d.check_y + (checkH() - checkBox()) / 2, .w = checkBox(), .h = checkBox() };
        if (d.checked) draw.fillRound(box, look.radius.glyph, p.accent, 1) else draw.strokeRound(box, look.radius.glyph, p.text, look.alpha.border_focused, look.stroke.hairline);
        if (d.checked) draw.symbolAt("checkmark", box.x + box.w / 2, box.y + box.h / 2, look.z(look.dialog.check_glyph), look.weight.bold, p.accent_fg, 1);
        draw.textMid(d.check_label, lay.confirm_pad + checkBox() + look.space.md, d.check_y + checkH() / 2, inner - checkBox() - look.space.md, look.z(look.font.label), p.secondary, .regular);
    }
    if (d.field != null) {
        // the reference design `FieldWell`: the background colour, the chip radius, the accent's line while it has focus.
        const f = u.Rect{ .x = lay.confirm_pad, .y = d.input_y, .w = inner, .h = look.dialog.field_h };
        draw.fillRound(f, look.radius.chip, p.background, 1);
        draw.strokeRound(f, look.radius.chip, p.accent, look.alpha.line, look.stroke.hairline);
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
        draw.button(rect, d.buttons[i].label, look.z(look.font.body), look.popup.ctlR(), kind, hot, p);
    }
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
    if (d.check_label.len > 0 and pt.y >= d.check_y and pt.y < d.check_y + checkH() and pt.x >= lay.confirm_pad) {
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
        36, 76 => if (defaultButton(d)) |i| finishDialog(d.host, i),
        else => {},
    }
}

/// Return and Escape in the text field.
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
};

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
    fadeIn(p.chrome);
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

/// A button showing `labels[selected]` that opens the kit menu on click. Its state lives as long as the
/// process (settings pages are rebuilt rarely and each button is a few dozen bytes).
pub fn makePopupButton(frame: u.Rect, labels: []const []const u8, selected: usize, ctx: ?*anyopaque, on_pick: *const fn (ctx: ?*anyopaque, index: usize) void) objc.Object {
    ensureClasses();
    const st = gpa.create(PopBtn) catch unreachable;
    const copy = gpa.alloc([]const u8, labels.len) catch unreachable;
    for (labels, 0..) |l, i| copy[i] = gpa.dupe(u8, l) catch "";
    st.* = .{ .labels = copy, .selected = selected, .ctx = ctx, .on_pick = on_pick };
    const v = popbtn_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    v.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(st))));
    addTracking(v, v.value);
    return v;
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
    showMenu(u.obj(win), v, .{ .x = 0, .y = b.h + 2 }, items[0..n], self, popbtnPicked);
}


// VoiceOver for the menu and the dialog: the same rows the eye sees, as elements.

fn menuAxChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const m = menuOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const items = menuItems(m);
    var buf: [max_items]lay.MenuItem = undefined;
    const li = layoutItems(items, &buf);
    const specs = a.alloc(a11y.Spec, items.len) catch return null;
    var n: usize = 0;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    for (items, 0..) |it, i| {
        if (it.rule) continue;
        const lb = a.alloc(u8, 200) catch return null;
        const ib = a.alloc(u8, 24) catch return null;
        specs[n] = .{
            .role = a11y.roles.menu_item,
            .label = a11y_text.menuItemLabel(lb, it.title, it.checked, it.children.len > 0, it.key),
            .rect = .{ .x = 0, .y = lay.menuItemTop(li, m.depth > 0, i) - m.scroll, .w = b.w, .h = lay.menu_row },
            .enabled = it.enabled,
            .ident = std.fmt.bufPrint(ib, "menu:{d}", .{i}) catch "",
        };
        n += 1;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

fn menuAxPress(rest: []const u8) void {
    const i = std.fmt.parseInt(usize, rest, 10) catch return;
    for (hosts.items) |h| if (h.menu) |m| return menuChoose(m, i);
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
    const specs = a.alloc(a11y.Spec, d.btns.n) catch return null;
    for (d.btns.rects[0..d.btns.n], specs, 0..) |r, *sp, i| {
        const ib = a.alloc(u8, 24) catch return null;
        sp.* = .{
            .role = a11y.roles.button,
            .label = if (i < d.buttons.len) d.buttons[i].label else "Button",
            .rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h },
            .ident = std.fmt.bufPrint(ib, "dlg:{d}", .{i}) catch "",
        };
    }
    return a11y.elements(u.obj(self), specs);
}

fn dialogAxPress(rest: []const u8) void {
    const i = std.fmt.parseInt(usize, rest, 10) catch return;
    for (hosts.items) |h| if (h.dialog != null) return finishDialog(h, i);
}
