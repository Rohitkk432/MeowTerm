//! W3: the drag-to-grant helper for Full Disk Access (macOS has no button for it). Opens the Privacy & Security pane, and
//! shows a small floating panel beside the System Settings window with MeowTerm's icon, which can be dragged into the
//! list (the drag carries the app bundle's file URL). A looped hint (Core Animation, no timer) shows the icon moving
//! toward the list; the panel turns green when the read-only probe in app/perms.zig sees access.
//!
//! Placement: the System Settings window is found with CGWindowListCopyWindowInfo by owner name (window bounds need no
//! permission). Not found in a few tries: the panel floats at the top right of the screen and the Settings pane is still
//! open, which the text says. shortcut: the panel does not follow a Settings window that is moved afterwards.
//!
//! Timers: none while idle. While the panel is visible one check (`probeTick`, 1 s, then 3 s) looks for the grant and stops after 10 min, when the
//! panel closes or access is seen. Under Reduce Motion the hint is a still arrow. One panel is kept for reuse; its
//! animation layer is removed whenever it is hidden.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const overlay = @import("overlay.zig");
const a11y = @import("a11y.zig");
const pk = @import("panelkeys.zig");
const perms = @import("../app/perms.zig");
const applog = @import("../app/log.zig");

const W: f64 = 320;
const H: f64 = 184;
const tile: f64 = 64;

var panel: ?objc.Object = null;
var view: objc.Object = undefined;
var ghost: ?objc.Object = null;
var dir: f64 = -1; // -1: the Settings list is to the left of the panel
var granted = false;
var paused = false;
var floating_note = false;
var gen: u32 = 0;
var tries: u32 = 0;
var checks: u32 = 0;

extern "c" fn CGWindowListCopyWindowInfo(option: u32, relative_to: u32) ?*anyopaque;

fn ink() theme.Palette {
    return wnd.palette;
}

pub fn visible() bool {
    const p = panel orelse return false;
    return p.getProperty(bool, "isVisible");
}

/// Opens the pane and the panel.
pub fn open() void {
    openPane();
    ensure();
    granted = perms.status(.full_disk) == .granted;
    floating_note = false;
    gen +%= 1;
    tries = 0;
    checks = 0;
    place(true);
    const p = panel.?;
    view.msgSend(void, "setNeedsDisplay:", .{true});
    p.msgSend(void, "orderFrontRegardless", .{});
    startHint();
    schedulePlace();
    scheduleProbe();
}

fn openPane() void {
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.str(perms.pane(.full_disk)).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

pub fn close() void {
    gen +%= 1;
    stopHint();
    if (panel) |p| p.msgSend(void, "orderOut:", .{@as(?*anyopaque, null)});
}

// Placement

const Found = struct { r: u.Rect };

/// The System Settings window's frame in screen coordinates with the origin at the bottom left (Cocoa), or null.
fn settingsFrame() ?Found {
    // On screen only (1) without desktop elements (16).
    const raw = CGWindowListCopyWindowInfo(1 | 16, 0) orelse return null;
    const arr = objc.Object.fromId(raw);
    defer arr.msgSend(void, "release", .{});
    const n = arr.msgSend(u64, "count", .{});
    var best: ?Found = null;
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const d = arr.msgSend(objc.Object, "objectAtIndex:", .{i});
        const owner = d.msgSend(u.Id, "objectForKey:", .{u.str("kCGWindowOwnerName").value});
        if (owner == null) continue;
        if (!std.mem.eql(u8, u.utf8(u.obj(owner)), "System Settings")) continue;
        const b = d.msgSend(u.Id, "objectForKey:", .{u.str("kCGWindowBounds").value});
        if (b == null) continue;
        const bo = u.obj(b);
        const x = num(bo, "X");
        const y = num(bo, "Y");
        const w = num(bo, "Width");
        const h = num(bo, "Height");
        if (w < 200 or h < 200) continue;
        const sh = mainScreenHeight();
        best = .{ .r = .{ .x = x, .y = sh - y - h, .w = w, .h = h } };
        break;
    }
    return best;
}

fn num(d: objc.Object, key: [:0]const u8) f64 {
    const v = d.msgSend(u.Id, "objectForKey:", .{u.str(key).value});
    if (v == null) return 0;
    return u.obj(v).msgSend(f64, "doubleValue", .{});
}

fn mainScreenHeight() f64 {
    const screens = u.cls("NSScreen").msgSend(objc.Object, "screens", .{});
    if (screens.msgSend(u64, "count", .{}) == 0) return 900;
    const s = screens.msgSend(objc.Object, "objectAtIndex:", .{@as(u64, 0)});
    return s.getProperty(u.Rect, "frame").h;
}

fn screenFrame() u.Rect {
    const s = u.cls("NSScreen").msgSend(objc.Object, "mainScreen", .{});
    if (s.value == null) return .{ .x = 0, .y = 0, .w = 1440, .h = 900 };
    return s.getProperty(u.Rect, "visibleFrame");
}

/// Beside the Settings window: to its right when there is room on that side, else to its left. Floating at the top right of
/// the screen when the window is not found (then `floating_note` says so in the panel).
fn place(first: bool) void {
    const p = panel orelse return;
    const sc = screenFrame();
    var x = sc.x + sc.w - W - 24;
    var y = sc.y + sc.h - H - 48;
    if (settingsFrame()) |f| {
        floating_note = false;
        const gap: f64 = 12;
        if (f.r.x + f.r.w + gap + W <= sc.x + sc.w) {
            x = f.r.x + f.r.w + gap;
            dir = -1;
        } else {
            x = @max(sc.x, f.r.x - gap - W);
            dir = 1;
        }
        y = std.math.clamp(f.r.y + f.r.h - H - 40, sc.y, sc.y + sc.h - H);
    } else if (!first) {
        floating_note = true;
        dir = -1;
    }
    p.msgSend(void, "setFrameOrigin:", .{u.Point{ .x = x, .y = y }});
    view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn placeCb(ctx: ?*anyopaque) callconv(.c) void {
    if (@intFromPtr(ctx) != gen or !visible()) return;
    tries += 1;
    const had = settingsFrame() != null;
    place(false);
    if (had) {
        restartHint();
        return;
    }
    // Settings opens a moment after the link: look again a few times, then keep the floating panel.
    if (tries < 8) schedulePlace() else {
        floating_note = true;
        view.msgSend(void, "setNeedsDisplay:", .{true});
        applog.info("grant", "System Settings window not found: the panel floats", .{});
    }
}

fn schedulePlace() void {
    u.onMainAfter(600, @ptrFromInt(@as(usize, gen)), placeCb);
}

// The grant check

fn probeTick(ctx: ?*anyopaque) callconv(.c) void {
    if (@intFromPtr(ctx) != gen or !visible()) return;
    checks += 1;
    if (perms.status(.full_disk) == .granted) {
        granted = true;
        stopHint();
        view.msgSend(void, "setNeedsDisplay:", .{true});
        return;
    }
    // Ten minutes at most: after that the panel stays, and the Welcome card or Settings read the state when asked.
    if (checks < 220) scheduleProbe() else stopHint();
}

fn scheduleProbe() void {
    // 1 s for the first 30 s, then every 3 s: the same ten minutes with a third of the main-thread stat calls.
    u.onMainAfter(if (checks < 30) 1000 else 3000, @ptrFromInt(@as(usize, gen)), probeTick);
}

// The panel

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn tileRect() u.Rect {
    const x = if (dir < 0) W - 24 - tile else 24;
    return .{ .x = x, .y = 84, .w = tile, .h = tile };
}

fn targetRect() u.Rect {
    const x = if (dir < 0) 24.0 else W - 24 - 120;
    return .{ .x = x, .y = 84, .w = 120, .h = tile };
}

fn pauseRect() u.Rect {
    return .{ .x = W - 24 - 56, .y = H - 30, .w = 56, .h = 20 };
}

fn closeRect() u.Rect {
    return .{ .x = W - 32, .y = 10, .w = 22, .h = 22 };
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    _ = self;
    const p = ink();
    draw.fillRound(.{ .x = 0, .y = 0, .w = W, .h = H }, 14, p.background, 1);
    draw.strokeRound(.{ .x = 0.5, .y = 0.5, .w = W - 1, .h = H - 1 }, 14, p.text, 0.16, look.stroke.hairline);
    draw.textMid("Allow Full Disk Access", 20, 22, W - 70, 14, p.text, .semibold);
    draw.symbolAt("xmark", W - 21, 21, 11, look.weight.medium, p.secondary, 1);
    const msg: []const u8 = if (granted) "Access seen. Reopen MeowTerm if a command still cannot read protected folders." else "Drag this icon into the list in System Settings, then switch it on.";
    draw.textWrapped(msg, .{ .x = 20, .y = 40, .w = W - 40, .h = 34 }, 12, if (granted) p.success else p.secondary, .regular);
    const tr = tileRect();
    draw.fillRound(tr, 14, p.surface, 1);
    draw.strokeRound(tr, 14, p.accent, if (granted) 0.2 else 0.7, 1);
    draw.appIcon(.{ .x = tr.x + 8, .y = tr.y + 8, .w = tile - 16, .h = tile - 16 });
    const gr = targetRect();
    draw.strokeRound(gr, 10, p.secondary, 0.5, 1);
    draw.textMid(if (floating_note) "the Full Disk Access list" else "System Settings list", gr.x + 8, gr.y + gr.h / 2 - 8, gr.w - 16, 11, p.secondary, .regular);
    draw.textMid(if (floating_note) "(Settings not found, drag from here)" else "", gr.x + 8, gr.y + gr.h / 2 + 8, gr.w - 16, 10, p.tertiary, .regular);
    // Still arrow: always drawn between tile and list, the moving icon is the hint on top of it.
    const ax = if (dir < 0) tr.x - 18 else tr.x + tile + 18;
    draw.symbolAt(if (dir < 0) "arrow.left" else "arrow.right", ax, tr.y + tile / 2, 16, look.weight.medium, p.accent, if (granted) 0.2 else 0.9);
    if (!granted) draw.textMid("Waiting for access\u{2026}", 20, H - 20, 180, 11, p.tertiary, .regular);
    if (!granted and !overlay.reduceMotion()) draw.textMid(if (paused) "Play" else "Pause", pauseRect().x + 8, H - 20, 48, 11, p.secondary, .regular);
}

fn inRect(r: u.Rect, pt: u.Point) bool {
    return pt.x >= r.x and pt.x < r.x + r.w and pt.y >= r.y and pt.y < r.y + r.h;
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str(if (granted) "Full Disk Access is on" else "Allow Full Disk Access. In System Settings press the add button of the list and choose MeowTerm, then switch it on.").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const all = [_]pk.Stop{
        .{ .id = 0, .label = "Close", .rect = closeRect() },
        .{ .id = 1, .label = if (paused) "Play the hint" else "Pause the hint", .rect = pauseRect() },
    };
    return pk.children(self, "grant:", all[0..if (granted or overlay.reduceMotion()) 1 else 2]);
}

fn axPressed(rest: []const u8) void {
    if (pk.idOf(rest) == 0) close() else togglePause();
}

fn togglePause() void {
    paused = !paused;
    if (paused) stopHint() else startHint();
    view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const v = u.obj(self);
    const pt = v.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    if (inRect(closeRect(), pt)) return close();
    if (inRect(pauseRect(), pt) and !granted) return togglePause();
    if (inRect(tileRect(), pt)) startDrag(v, u.obj(ev));
}

/// The drag carries the app bundle's file URL, like dragging MeowTerm.app from Finder onto the list.
fn startDrag(v: objc.Object, ev: objc.Object) void {
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{});
    const path = bundle.getProperty(objc.Object, "bundlePath");
    if (path.value == null) return;
    const url = u.cls("NSURL").msgSend(objc.Object, "fileURLWithPath:", .{path.value});
    const item = u.cls("NSDraggingItem").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithPasteboardWriter:", .{url.value});
    defer item.msgSend(void, "release", .{});
    const img = u.app().getProperty(u.Id, "applicationIconImage");
    const tr = tileRect();
    item.msgSend(void, "setDraggingFrame:contents:", .{ u.Rect{ .x = tr.x + 8, .y = tr.y + 8, .w = tile - 16, .h = tile - 16 }, img });
    const arr = u.cls("NSArray").msgSend(objc.Object, "arrayWithObject:", .{item.value});
    _ = v.msgSend(objc.Object, "beginDraggingSessionWithItems:event:source:", .{ arr.value, ev.value, v.value });
}

fn dragMask(_: u.Id, _: u.Sel, _: u.Id, _: i64) callconv(.c) u64 {
    return 1; // NSDragOperationCopy
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

fn ensure() void {
    if (panel != null) return;
    const cls = u.defineClass("NSView", "MTGrantPanelView", null, .{
        .{ "isFlipped", isFlipped },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "acceptsFirstMouse:", acceptsFirstMouse },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityLabel", axLabel },
        .{ "accessibilityChildren", axChildren },
        .{ "draggingSession:sourceOperationMaskForDraggingContext:", dragMask },
    }, "NSDraggingSource");
    a11y.registerPress("grant:", axPressed);
    const frame = u.Rect{ .x = 0, .y = 0, .w = W, .h = H };
    // Borderless (0) and non-activating (1 << 7): taking a drag does not pull MeowTerm in front of System Settings.
    const p = u.cls("NSPanel").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 << 7), @as(u64, 2), false });
    p.msgSend(void, "setReleasedWhenClosed:", .{false});
    p.msgSend(void, "setOpaque:", .{false});
    p.msgSend(void, "setBackgroundColor:", .{u.cls("NSColor").msgSend(objc.Object, "clearColor", .{}).value});
    p.msgSend(void, "setHasShadow:", .{true});
    p.msgSend(void, "setLevel:", .{@as(i64, 3)}); // floating
    p.msgSend(void, "setHidesOnDeactivate:", .{false});
    p.msgSend(void, "setCollectionBehavior:", .{@as(u64, (1 << 0) | (1 << 8))}); // all spaces, over full-screen apps
    p.msgSend(void, "setMovableByWindowBackground:", .{false});
    view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    p.msgSend(void, "setContentView:", .{view.value});
    view.msgSend(void, "release", .{}); // the window keeps its own reference
    panel = p;
}

// The looped hint: a copy of the icon slides from the tile toward the list, fades, and starts again. Core Animation runs it
// on the render server. Removed when the panel is hidden, paused, granted, or under Reduce Motion.

fn startHint() void {
    stopHint();
    if (granted or paused or checks >= 220 or overlay.reduceMotion()) return;
    const tr = tileRect();
    const g = u.cls("NSImageView").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = tr.x + 8, .y = tr.y + 8, .w = tile - 16, .h = tile - 16 }});
    g.msgSend(void, "setImage:", .{u.app().getProperty(u.Id, "applicationIconImage")});
    g.msgSend(void, "setWantsLayer:", .{true});
    view.msgSend(void, "addSubview:", .{g.value});
    g.msgSend(void, "release", .{});
    ghost = g;
    const layer = g.getProperty(objc.Object, "layer");
    const dx: f64 = dir * (tile + 40);
    const mv = u.cls("CABasicAnimation").msgSend(objc.Object, "animationWithKeyPath:", .{u.str("transform.translation.x").value});
    mv.msgSend(void, "setFromValue:", .{u.cls("NSNumber").msgSend(objc.Object, "numberWithDouble:", .{@as(f64, 0)}).value});
    mv.msgSend(void, "setToValue:", .{u.cls("NSNumber").msgSend(objc.Object, "numberWithDouble:", .{dx}).value});
    const fade = u.cls("CABasicAnimation").msgSend(objc.Object, "animationWithKeyPath:", .{u.str("opacity").value});
    fade.msgSend(void, "setFromValue:", .{u.cls("NSNumber").msgSend(objc.Object, "numberWithDouble:", .{@as(f64, 0.9)}).value});
    fade.msgSend(void, "setToValue:", .{u.cls("NSNumber").msgSend(objc.Object, "numberWithDouble:", .{@as(f64, 0.0)}).value});
    const grp = u.cls("CAAnimationGroup").msgSend(objc.Object, "animation", .{});
    grp.msgSend(void, "setAnimations:", .{u.cls("NSArray").msgSend(objc.Object, "arrayWithObjects:count:", .{ &[_]u.Id{ mv.value, fade.value }, @as(u64, 2) }).value});
    grp.msgSend(void, "setDuration:", .{@as(f64, 1.8)});
    grp.msgSend(void, "setRepeatCount:", .{@as(f32, std.math.inf(f32))});
    grp.msgSend(void, "setTimingFunction:", .{u.cls("CAMediaTimingFunction").msgSend(objc.Object, "functionWithName:", .{u.str("easeInEaseOut").value}).value});
    layer.msgSend(void, "addAnimation:forKey:", .{ grp.value, u.str("meow-drag-hint").value });
}

fn stopHint() void {
    if (ghost) |g| {
        g.getProperty(objc.Object, "layer").msgSend(void, "removeAllAnimations", .{});
        g.msgSend(void, "removeFromSuperview", .{});
        ghost = null;
    }
}

fn restartHint() void {
    startHint();
}

/// The app came to the front (the user may have just switched the setting on): look once.
pub fn activated() void {
    if (!visible() or granted) return;
    if (perms.status(.full_disk) == .granted) {
        granted = true;
        stopHint();
        view.msgSend(void, "setNeedsDisplay:", .{true});
    }
}
