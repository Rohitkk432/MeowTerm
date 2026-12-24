//! The 40 point title row across the top of a window. The traffic lights sit at its left. With the sidebar: its toggle and +, then
//! the open tab's title and branch. With the tabs on top: the tab strip (tabstrip.zig), then +. In both, at the right end: the
//! agents that need you (or work), the plan usage, History, the notifications, Keep Mac awake, Settings and the More menu, which holds
//! the rest and what a narrow window has no room for. Empty space drags the window and a double
//! click on it zooms the window (M4). Sizes are in look.zig and the button arithmetic in geometry.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const geometry = @import("geometry.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const commands = @import("commands.zig");
const settings = @import("settings.zig");
const overlay = @import("overlay.zig");
const agentbar = @import("agentbar.zig");
const agents = @import("../agent/manager.zig");
const agent_state = @import("../agent/state.zig");
const control = @import("../agent/control.zig");
const tabstrip = @import("tabstrip.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const boardui = @import("boardui.zig");
const notifications = @import("notifications.zig");
const agentsinbox = @import("agentsinbox.zig");
const rowanim = @import("rowanim.zig");
const statusbar = @import("statusbar.zig");
const keymode = @import("keymode.zig");
const keys = @import("keys.zig");
const focus = @import("focus.zig");
const sidebar = @import("sidebar.zig");
const title_layout = @import("title_layout.zig");
const tabtip = @import("../model/tabtip.zig");
const fsutil = @import("../agent/fsutil.zig");
const remote = @import("../ipc/remote.zig");
const remoteui = @import("remoteui.zig");
const gitwatch = @import("../agent/gitwatch.zig");
const notch = @import("notch.zig");
const usageui = @import("usageui.zig");
const a11y = @import("a11y.zig");

const Win = window.Win;
const Button = geometry.TitleButton;
const z = look.z;
const gpa = std.heap.c_allocator;

var view_class: ?objc.Class = null;

/// What the keyboard can stand on in the row. The strip is one stop: the arrows move between its tabs.
const Stop = enum { strip, side, new_tab, waiting, usage, history, bell, awake, settings, more };

pub const State = struct {
    hover: ?Button = null,
    strip: tabstrip.State = .{},
    kbd: ?Stop = null,
    /// + is pressed: a release opens a tab, a long press the menu. The count tells a late timer from the current press.
    plus_down: bool = false,
    plus_gen: u32 = 0,
};

pub fn create(w: *Win, width: f64) objc.Object {
    a11y.registerPress("title:", axPress);
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTTitleRow", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "mouseDownCanMoveWindow", canMove },
            .{ "acceptsFirstResponder", acceptsFirstResponder },
            .{ "resignFirstResponder", resignFirstResponder },
            .{ "keyDown:", keyDown },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "otherMouseUp:", otherMouseUp },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "scrollWheel:", scrollWheel },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
            .{ "isAccessibilityElement", a11y.yes },
            .{ "accessibilityRole", a11y.roleGroup },
            .{ "accessibilityLabel", axLabel },
            .{ "accessibilityChildren", axChildren },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = width, .h = geometry.titleRowH() }});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 8)}); // grows with the window, stays at the top
    // mouseEnteredAndExited | mouseMoved | activeAlways | inVisibleRect
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{}); // the view keeps its own reference
    overlay.registerUndoableTooltip(view, tooltipFor); // `window.windowWillClose` unregisters it
    return view;
}

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    if (w.dead) return null;
    return w;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

// Dragging is done by hand in mouseDown, so the buttons can take clicks.
fn canMove(_: u.Id, _: u.Sel) callconv(.c) bool {
    return false;
}

pub fn redraw(w: *Win) void {
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    statusbar.redraw(w);
}

/// Resize mode shows its hint in the title row of the sidebar layout, or in the status bar when that is on; else it must not start.
pub fn hintVisible() bool {
    return runtime.settings.vertical_tabs or statusbar.height() > 0;
}

/// Tells geometry how the row looks at this width, so that every button's place is right for the draw, the clicks, the tooltips and
/// the menus that follow.
pub fn sync(w: *Win, width: f64, _: f64) void {
    var t = geometry.Title{ .sidebar = runtime.settings.vertical_tabs, .side_w = if (w.sidebar_visible) w.currentWidth() else 0, .full_screen = w.fullscreen };
    var pb: [48]u8 = undefined;
    const label = agentText(&pb);
    if (label.len > 0) t.waiting_w = @ceil(draw.textWidth(label, z(look.font.label), .semibold)) + 2 * z(look.title_row.chip_pad);
    if (agents.slotAt(0) != null) t.usage_w = z(look.title_row.button);
    if (width >= z(look.tab.usage_min_w)) if (usageOf(w)) |us| {
        t.usage_w = z(usage_ring + 6) + @ceil(draw.textWidth(percent(&pb, us.frac), z(look.font.label), .semibold)) + 2 * z(look.title_row.chip_pad);
    };
    t.icons = .initMany(&geometry.title_leave);
    if (!runtime.settings.notify_history) t.icons.remove(.bell);
    geometry.setTitle(t);
    // A narrow window keeps room for the title or the tabs: icons go into More one by one, the usage last.
    const start = if (t.sidebar) geometry.titleButtonX(width, .new_tab) + z(look.title_row.button) else geometry.rowInsetX();
    const room = z(if (t.sidebar) look.title_row.title_room else look.title_row.strip_room);
    for (geometry.title_leave) |b| {
        if (geometry.titleRoomEnd(width) - start >= room) break;
        t.icons.remove(b);
        geometry.setTitle(t);
    }
    if (geometry.titleRoomEnd(width) - start < room) t.usage_w = 0;
    geometry.setTitle(t);
    // A window too narrow for the pill: More and the menu bar still lead to the agents.
    if (t.sidebar and geometry.titleButtonX(width, .waiting) < geometry.titleButtonX(width, .new_tab) + z(look.title_row.button + look.space.xs)) {
        t.waiting_w = 0;
        geometry.setTitle(t);
    }
    if (t.sidebar) return;
    const d = tabstrip.compute(w, width);
    t.plus_x = tabstrip.endX(&d);
    geometry.setTitle(t);
}

const usage_ring: f64 = 14;

/// "2 need you" when an agent waits for an answer, else "1 working", else nothing. Every window's agents count.
fn agentText(buf: []u8) []const u8 {
    const c = agents.census();
    if (c.needs_you > 0) return std.fmt.bufPrint(buf, "{d} need{s} you", .{ c.needs_you, if (c.needs_you == 1) "s" else "" }) catch "";
    if (c.working > 0) return std.fmt.bufPrint(buf, "{d} working", .{c.working}) catch "";
    return "";
}

const Usage = struct { slot: agents.Slot, frac: f64 };

/// The plan usage of the open tab's agent, else of the first login that has a reading. Null until there is one.
fn usageOf(w: *Win) ?Usage {
    if (agents.entryOfActive(w)) |e| if (e.reading() != null) if (usageIn(agents.slotOfEntry(e))) |x| return x;
    var i: usize = 0;
    while (agents.slotAt(i)) |s| : (i += 1) if (usageIn(s)) |x| return x;
    return null;
}

fn usageIn(s: agents.Slot) ?Usage {
    if (!agents.meterShown(s.p)) return null;
    const r = agents.meterOfSlot(s).reading orelse return null;
    return .{ .slot = s, .frac = r.main() orelse return null };
}

fn percent(buf: []u8, frac: f64) []const u8 {
    return std.fmt.bufPrint(buf, "{d:.0}%", .{frac * 100}) catch "";
}

// A short pulse on the pill when a new agent starts to need you: three soft beats, then it stops by itself. Frames come from one
// chain of timers that ends when the pulse ends; under Reduce Motion there is no pulse.
const pulse_ms: i64 = 900;
var pulse_start: i64 = 0;
var pulse_ticking = false;

pub fn pulseChip() void {
    if (overlay.reduceMotion()) return;
    pulse_start = u.nowMs();
    if (pulse_ticking) return;
    pulse_ticking = true;
    u.onMainAfter(83, null, pulseTick);
}

fn pulseTick(_: ?*anyopaque) callconv(.c) void {
    for (window.wins.items) |w| if (!w.dead) redraw(w);
    if (u.nowMs() - pulse_start < pulse_ms) return u.onMainAfter(83, null, pulseTick);
    pulse_ticking = false;
}

/// 1 when idle; dips and returns while the pulse runs.
fn pulseFactor() f64 {
    if (!pulse_ticking) return 1;
    const el = u.nowMs() - pulse_start;
    return if (el >= pulse_ms) 1 else rowanim.pulseAlpha(el, 150, 0.3);
}

// Drawing

/// The agents and a usage with a reading are pills with words; every other button is an icon.
fn isPill(btn: Button) bool {
    return btn == .waiting or (btn == .usage and geometry.titleButtonW(.usage) > z(look.title_row.button));
}

fn symbolOf(btn: Button) [:0]const u8 {
    return switch (btn) {
        .side => "sidebar.left",
        .new_tab => "plus",
        .usage => "gauge.with.dots.needle.33percent",
        .history => "clock",
        .bell => "bell",
        .awake => if (awakeOn()) "cup.and.heat.waves" else "cup.and.saucer",
        .settings => "gearshape",
        .waiting, .more => "ellipsis",
    };
}

fn awakeOn() bool {
    return agents.awakeMode() != .off or agents.lid_closed;
}

/// The events nobody has seen yet show as a point on the bell, or on More while the bell is in there.
fn unseenOn(btn: Button) bool {
    const at: Button = if (geometry.titleButtonW(.bell) > 0) .bell else .more;
    return btn == at and runtime.settings.notify_history and notifications.unseen() > 0;
}

fn buttonRect(b: u.Rect, btn: Button) u.Rect {
    const h = z(if (isPill(btn)) look.title_row.chip_h else look.title_row.button);
    return .{ .x = geometry.titleButtonX(b.w, btn), .y = (b.h - h) / 2, .w = geometry.titleButtonW(btn), .h = h };
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    // One ground for this row, the sidebar and the gaps between the panels.
    draw.fillRect(b, pal.sidebar, 1);
    sync(w, b.w, b.h);
    const kbd = w.title_state.kbd;
    if (runtime.settings.vertical_tabs) drawTitle(w, b, pal) else tabstrip.drawStrip(w, b, kbd == .strip);
    for (geometry.title_buttons) |btn| {
        const r = buttonRect(b, btn);
        if (r.w <= 0) continue;
        const hot = w.title_state.hover != null and w.title_state.hover.? == btn;
        const fg = if (hot) pal.text else pal.secondary;
        const radius = if (isPill(btn)) r.h / 2 else z(look.corner);
        if (btn == .waiting) drawAgentPill(r, hot, pal) else if (isPill(btn)) drawUsagePill(w, r, hot, pal) else {
            if (hot) draw.fillRound(r, radius, pal.surface_hover, 1);
            draw.symbolAt(symbolOf(btn), r.x + r.w / 2, r.y + r.h / 2, z(look.title_row.symbol), look.weight.medium, if (btn == .awake and awakeOn()) pal.accent else fg, 1);
            if (unseenOn(btn)) draw.fillDot(r.x + r.w / 2 + z(9), r.y + r.h / 2 - z(6), z(look.notifications.dot), pal.accent);
        }
        if (kbd != null and stopOf(btn) == kbd.?) draw.focusRing(.{ .x = r.x + 2, .y = r.y + 2, .w = r.w - 4, .h = r.h - 4 }, radius - 2, pal);
    }
}

fn drawAgentPill(r: u.Rect, hot: bool, pal: theme.Palette) void {
    var tb: [48]u8 = undefined;
    const label = agentText(&tb);
    const needs = agents.census().needs_you > 0;
    const wash: f64 = if (pal.is_light) 0.24 else 0.20;
    const ground = if (needs) pal.sidebar.mix((if (hot) wash * 1.5 else wash) * pulseFactor(), pal.warning) else if (hot) pal.surface_raised else pal.surface_hover;
    draw.fillCapsule(r, ground, 1);
    draw.textMid(label, r.x + z(look.title_row.chip_pad), r.y + r.h / 2, r.w, z(look.font.label), if (needs) pal.warning else pal.secondary, .semibold);
}

fn drawUsagePill(w: *Win, r: u.Rect, hot: bool, pal: theme.Palette) void {
    const us = usageOf(w) orelse return;
    draw.fillCapsule(r, if (hot) pal.surface_raised else pal.surface_hover, 1);
    const c = switch (agent_state.meterLevel(us.frac)) {
        .ok => pal.accent,
        .warn => pal.warning,
        .danger => pal.danger,
    };
    const x = r.x + z(look.title_row.chip_pad);
    draw.ringProgress(x + z(usage_ring) / 2, r.y + r.h / 2, z(usage_ring - 2), us.frac, c, pal.text, z(2));
    var tb: [8]u8 = undefined;
    draw.textMid(percent(&tb, us.frac), x + z(usage_ring + 6), r.y + r.h / 2, r.w, z(look.font.label), if (hot) pal.text else pal.secondary, .semibold);
}

/// The open tab's name, in line with the terminal's own text, and after it the branch of an agent's folder or the folder of a
/// shell. While resize mode runs its hint takes the right end of the room.
fn drawTitle(w: *Win, b: u.Rect, pal: theme.Palette) void {
    const card = w.split.getProperty(u.Rect, "frame").x + w.column.getProperty(u.Rect, "frame").x;
    const left = @max(card, geometry.titleButtonX(b.w, .new_tab) + z(look.title_row.button)) + z(look.space.xl);
    const right = geometry.titleRoomEnd(b.w);
    if (right - left < z(look.space.xl)) return;
    const cy = b.h / 2;
    const id = w.model.active;
    const title = sidebar.titleOf(w, id);
    const fs = z(look.font.body);
    const sfs = z(look.font.body - 1);
    var sb: [300]u8 = undefined;
    const sub = subtitle(w, id, &sb);
    const name_nat: f64 = if (title.len > 0) draw.textWidth(title, fs, .rounded_semibold) + 2 else 0;
    var hint = keymode.label(w);
    if (hint) |m| if (draw.pillWidth(m, z(look.font.label), z(look.status_bar.block_pad)) > (right - left) * 0.7) {
        hint = keymode.label_short;
    };
    if (hint) |m| {
        const plan = title_layout.planHint(left, right, z(look.space.xl), name_nat, draw.pillWidth(m, z(look.font.label), z(look.status_bar.block_pad)));
        draw.textMid(title, left, cy, plan.name_w, fs, pal.text, .rounded_semibold);
        const bh = z(look.status_bar.block_h);
        return draw.pill(.{ .x = plan.sub_x, .y = cy - bh / 2, .w = plan.sub_w, .h = bh }, m, z(look.font.label), pal.accent, look.alpha.needs_pill * 2, pal.accent);
    }
    const plan = title_layout.plan(left, right, z(10), name_nat, if (sub.len > 0) draw.textWidth(sub, sfs, .regular) + 2 else 0, z(40));
    draw.textMid(title, left, cy, plan.name_w, fs, pal.text, .rounded_semibold);
    if (plan.sub_w > 0) draw.textMid(sub, plan.sub_x, cy, plan.sub_w, sfs, pal.tertiary, .regular);
}

fn subtitle(w: *Win, id: @TypeOf(w.model.active), buf: []u8) []const u8 {
    const cwd = w.model.activeCwd(id) orelse return "";
    gitwatch.touch(cwd, false);
    gitwatch.on_change = sidebar.onGitChange;
    const branch = if (gitwatch.lookup(cwd)) |g| g.branch else "";
    const agent = if (agents.entryOfTab(w, id)) |e| e.reading() != null else false;
    if (agent and branch.len > 0) return branch;
    var pb: [256]u8 = undefined;
    const path = tabtip.tildePath(&pb, cwd, fsutil.home());
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ path, if (branch.len > 0) " \u{b7} " else "", branch }) catch "";
}

// Mouse

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    if (geometry.titleButtonAt(b.w, p.x, p.y)) |btn| {
        if (btn != .new_tab) return press(w, btn);
        const st = &w.title_state;
        st.plus_down = true;
        st.plus_gen +%= 1;
        plus_win = w.uid;
        return u.onMainAfter(long_press_ms, @ptrFromInt(@as(usize, st.plus_gen) + 1), longPress);
    }
    const clicks = u.obj(event).getProperty(i64, "clickCount");
    if (!runtime.settings.vertical_tabs and tabstrip.down(w, p, b.w, clicks)) return;
    // Empty space: a double click zooms the window, a press drags it.
    if (clicks >= 2) {
        w.ns.msgSend(void, "performZoom:", .{@as(?*anyopaque, null)});
    } else {
        w.ns.msgSend(void, "performWindowDragWithEvent:", .{event});
    }
}

const long_press_ms = 450;
var plus_win: u64 = 0;

fn longPress(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(plus_win) orelse return;
    const st = &w.title_state;
    if (!st.plus_down or @as(usize, st.plus_gen) + 1 != @intFromPtr(ctx)) return;
    st.plus_down = false;
    plusMenu(w);
}

/// A click on a button, or Return on it.
fn press(w: *Win, btn: Button) void {
    switch (btn) {
        .side => commands.toggleCollapsed(w),
        .new_tab => commands.newTab(w),
        .waiting => agentsinbox.toggle(w),
        .usage => if (if (usageOf(w)) |us| us.slot else agents.slotAt(0)) |sl| usageui.show(w, sl),
        .history => agentbar.openHistory(w),
        .bell => notifications.toggle(w),
        .awake => awakeMenu(w),
        .settings => settings.show(null),
        .more => moreMenu(w),
    }
}

fn mouseDragged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    tabstrip.dragged(w, pointOf(self, event), b.w);
}

fn mouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = pointOf(self, event);
    sync(w, b.w, b.h);
    if (w.title_state.plus_down) {
        w.title_state.plus_down = false;
        if (geometry.titleButtonAt(b.w, p.x, p.y) == .new_tab) press(w, .new_tab);
        return;
    }
    if (!runtime.settings.vertical_tabs) tabstrip.up(w, p, b.w);
}

/// The middle button closes a tab.
fn otherMouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs or u.obj(event).getProperty(i64, "buttonNumber") != 2) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    tabstrip.middleUp(w, pointOf(self, event), b.w);
}

fn rightMouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    if (geometry.titleButtonAt(b.w, p.x, p.y)) |btn| return if (btn == .new_tab) plusMenu(w);
    if (!runtime.settings.vertical_tabs) _ = tabstrip.rightDown(w, p, b.w);
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    const ev = u.obj(event);
    tabstrip.scroll(w, pointOf(self, event), ev.getProperty(f64, "scrollingDeltaX"), ev.getProperty(f64, "scrollingDeltaY"), b.w);
}

fn mouseMoved(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    if (!runtime.settings.vertical_tabs) tabstrip.moved(w, p, b.w);
    const h = geometry.titleButtonAt(b.w, p.x, p.y);
    if (h == .usage) if (usageOf(w)) |us| notch.hoverInline(u.obj(self), w.ns, us.slot, buttonRect(b, .usage));
    if (h == w.title_state.hover) return;
    if (w.title_state.hover == .usage) notch.leave(w.ns);
    w.title_state.hover = h;
    redraw(w);
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (w.title_state.hover == .usage) notch.leave(w.ns);
    w.title_state.hover = null;
    tabstrip.exited(w);
    redraw(w);
}

// Keyboard

fn stopOf(b: Button) Stop {
    return switch (b) {
        inline else => |t| @field(Stop, @tagName(t)),
    };
}

fn buttonOf(s: Stop) ?Button {
    return switch (s) {
        .strip => null,
        inline else => |t| @field(Button, @tagName(t)),
    };
}

/// The keyboard goes to the row: to the tabs, or with the sidebar to its toggle.
pub fn focusRow(w: *Win, last: bool) void {
    const b = w.title_view.getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    w.title_state.kbd = if (last) .more else if (runtime.settings.vertical_tabs) .side else .strip;
    focus.sidebar(w.title_view);
    redraw(w);
}

fn acceptsFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    const w = winOf(self) orelse return false;
    return w.title_state.kbd != null;
}

fn resignFirstResponder(self: u.Id, _: u.Sel) callconv(.c) bool {
    if (winOf(self)) |w| {
        w.title_state.kbd = null;
        redraw(w);
    }
    return true;
}

/// Tab and Shift-Tab walk the row, then go on to the agent bar or back to the sidebar. On the tabs Left and Right open the next
/// one, Return goes to it, Delete closes it, F2 renames it and Shift-F10 opens its menu. Return or Space presses a button, Down
/// opens the menu of +. Escape goes back to the terminal.
fn keyDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const at = w.title_state.kbd orelse return;
    const shift = u.obj(ev).getProperty(u64, "modifierFlags") & keys.MOD_SHIFT != 0;
    switch (u.obj(ev).msgSend(u16, "keyCode", .{})) {
        53 => window.focusPane(w),
        48 => step(w, if (shift) -1 else 1),
        123 => if (at == .strip) commands.cycle(w, -1) else step(w, -1),
        124 => if (at == .strip) commands.cycle(w, 1) else step(w, 1),
        125 => if (at == .new_tab) plusMenu(w) else if (at == .awake) awakeMenu(w),
        36, 76, 49 => if (buttonOf(at)) |btn| {
            press(w, btn);
            if (btn == .new_tab) window.focusPane(w); // typing goes into the new tab
        } else window.focusPane(w),
        51, 117 => if (at == .strip) commands.closeTabUser(w, w.model.active),
        120 => if (at == .strip) sidebar.beginRenameTab(w, w.model.active),
        109 => if (shift and at == .strip) if (tabstrip.tabBox(w, w.model.active)) |r| sidebar.menuAt(w, w.title_view, .{ .x = r.x, .y = r.y + r.h }, false, w.model.active),
        else => {},
    }
}

fn step(w: *Win, by: i32) void {
    const b = w.title_view.getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    const all = std.enums.values(Stop);
    var i: i64 = @backingInt(w.title_state.kbd.?);
    while (true) {
        i += by;
        if (i < 0) return if (runtime.settings.vertical_tabs and w.sidebar_visible) sidebar.focusSidebar(w) else window.focusPane(w);
        if (i >= all.len) return if (!agentbar.focusBar(w)) window.focusPane(w);
        const s = all[@intCast(i)];
        const shown = if (buttonOf(s)) |btn| geometry.titleButtonW(btn) > 0 else !runtime.settings.vertical_tabs;
        if (!shown) continue;
        w.title_state.kbd = s;
        return redraw(w);
    }
}

// Menus

const T_TERMINAL = 1;
const T_NEW_BOARD = 2;
const T_OPEN = 3;
const T_REOPEN = 4;
const T_HISTORY = 5;
const T_BELL = 6;
const T_PHONE = 7;
const T_SHORTCUTS = 8;
const T_SETTINGS = 9;
const T_USAGE = 10;
const T_SIDEBAR = 11;
const T_TOP = 12;
const T_AGENT = 20; // + provider
const T_AWAKE = 100;
const T_LID_CLOSED = 111;
const T_AS: i64 = 200;
var as_names: [8][24]u8 = undefined;
var as_len: [8]u8 = @splat(0);

/// The menu under +: what a tab can start with, then a folder, a board, the tab closed last.
fn plusMenu(w: *Win) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const items = plusItems(arena.allocator(), w) catch return;
    const b = w.title_view.getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    overlay.showMenuBelow(w.ns, w.title_view, buttonRect(b, .new_tab), false, items, w, menuPicked);
}

fn plusItems(a: std.mem.Allocator, w: *Win) ![]const overlay.Item {
    var out: std.ArrayList(overlay.Item) = .empty;
    const cwd = w.model.folder orelse runtime.defaultFolder() orelse w.model.activeCwd(w.model.active) orelse fsutil.home();
    try out.append(a, .{ .title = try std.fmt.allocPrint(a, "New tab in {s}", .{tabtip.tildePath(try a.alloc(u8, cwd.len + 1), cwd, fsutil.home())}), .header = true, .enabled = false });
    try out.append(a, .{ .title = "Terminal", .tag = T_TERMINAL, .glyph = "terminal", .key = sidebar.keyOf(a, .new_tab, "") });
    for ([_]agents.Provider{ .claude, .kiro, .codex }) |p| {
        if (!agents.enabled(p)) continue;
        const kids = if (p == .claude) try loginItems(a) else &.{};
        try out.append(a, .{ .title = control.providerName(p), .tag = T_AGENT + @as(i64, @backingInt(p)), .glyph = "sparkle", .enabled = agents.installed(p), .children = kids });
    }
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Open folder\u{2026}", .tag = T_OPEN, .glyph = "folder", .key = sidebar.keyOf(a, .open_folder, "") });
    try out.append(a, .{ .title = "New board", .tag = T_NEW_BOARD, .glyph = "square.grid.2x2", .key = sidebar.keyOf(a, .new_board, "") });
    try out.append(a, .{ .title = "Reopen closed tab", .tag = T_REOPEN, .glyph = "arrow.uturn.backward", .key = sidebar.keyOf(a, .reopen_tab, ""), .enabled = w.model.closed.items.len > 0 });
    return out.items;
}

/// "Start Claude as": your own login and each login claude-multi knows. Empty when claude-multi is off or knows none.
fn loginItems(a: std.mem.Allocator) ![]const overlay.Item {
    const accts = agents.multiAccounts();
    const n = @min(accts.len, as_names.len);
    if (!(runtime.settings.new_claude_as and runtime.settings.claude_multi and agents.multiBin() != null and n > 0)) return &.{};
    const kids = try a.alloc(overlay.Item, n + 2);
    kids[0] = .{ .title = "Start Claude as", .header = true, .enabled = false };
    kids[1] = .{ .title = "My login", .tag = T_AS, .glyph = "person.crop.circle" };
    for (accts[0..n], 0..) |*acct, i| {
        const nm = acct.nameText();
        @memcpy(as_names[i][0..nm.len], nm);
        as_len[i] = @intCast(nm.len);
        kids[i + 2] = .{ .title = as_names[i][0..nm.len], .tag = T_AS + 1 + @as(i64, @intCast(i)), .glyph = "person.crop.circle" };
    }
    return kids;
}

/// The More menu: the layout, the phone remote, the shortcuts, and every icon the row has no room for.
fn moreMenu(w: *Win) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const b = w.title_view.getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    const items = moreItems(arena.allocator(), w) catch return;
    overlay.showMenuBelow(w.ns, w.title_view, buttonRect(b, .more), true, items, w, menuPicked);
}

fn moreItems(a: std.mem.Allocator, w: *Win) ![]const overlay.Item {
    var out: std.ArrayList(overlay.Item) = .empty;
    const side = runtime.settings.vertical_tabs;
    const where = try a.dupe(overlay.Item, &.{
        .{ .title = "Sidebar", .tag = T_SIDEBAR, .checked = side, .glyph = "sidebar.left" },
        .{ .title = "Top", .tag = T_TOP, .checked = !side, .glyph = "menubar.rectangle" },
    });
    try out.append(a, .{ .title = "Show tabs in", .children = where, .key = if (side) "Sidebar" else "Top", .glyph = if (side) "sidebar.left" else "menubar.rectangle" });
    try out.append(a, .{ .rule = true });
    if (geometry.titleButtonW(.history) == 0) try out.append(a, .{ .title = "History", .tag = T_HISTORY, .glyph = "clock", .key = sidebar.keyOf(a, .history_toggle, "") });
    if (runtime.settings.notify_history and geometry.titleButtonW(.bell) == 0) {
        const n = notifications.unseen();
        try out.append(a, .{ .title = "Notifications", .tag = T_BELL, .glyph = "bell", .key = if (n > 0) try std.fmt.allocPrint(a, "{d} new", .{n}) else "" });
    }
    if (geometry.titleButtonW(.usage) == 0) if (agents.slotAt(0) != null) try out.append(a, .{ .title = "Usage", .tag = T_USAGE, .glyph = "gauge.with.dots.needle.33percent", .key = if (usageOf(w)) |us| percent(try a.alloc(u8, 8), us.frac) else "" });
    const cn = remote.chipNow();
    try out.append(a, .{ .title = "Phone remote", .tag = T_PHONE, .glyph = "iphone", .key = if (!cn.on or cn.state == .off) "Off" else "On", .note = if (cn.on and cn.state != .off) remote.chipLabelNow(try a.alloc(u8, 160)) else "" });
    const on = awakeOn();
    if (geometry.titleButtonW(.awake) == 0) try out.append(a, .{ .title = "Keep Mac awake", .glyph = symbolOf(.awake), .children = try awakeKids(a), .key = if (on) "" else "Off", .note = if (on) awakeNote(try a.alloc(u8, 96)) else "" });
    if (geometry.titleButtonW(.settings) == 0) try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Shortcuts", .tag = T_SHORTCUTS, .glyph = "keyboard" });
    if (geometry.titleButtonW(.settings) == 0) try out.append(a, .{ .title = "Settings\u{2026}", .tag = T_SETTINGS, .glyph = "gearshape", .key = sidebar.keyOf(a, .open_settings, "\u{2318},") });
    return out.items;
}

fn awakeKids(a: std.mem.Allocator) ![]overlay.Item {
    const awake = try a.create([6]overlay.Item);
    const tb = try a.create([2][48]u8);
    agentbar.awakeItems(awake, tb, T_AWAKE);
    const kids = try a.alloc(overlay.Item, awake.len + 2);
    @memcpy(kids[0..awake.len], awake);
    kids[awake.len] = .{ .rule = true };
    kids[awake.len + 1] = .{ .title = "With the lid closed", .key = "sudo", .tag = T_LID_CLOSED, .checked = agents.lid_closed };
    return kids;
}

/// The menu under the cup: a heading with the reason, then the modes.
fn awakeMenu(w: *Win) void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const kids = awakeKids(a) catch return;
    const items = a.alloc(overlay.Item, kids.len + 1) catch return;
    var nb: [96]u8 = undefined;
    items[0] = .{ .title = if (awakeOn()) awakeNote(&nb) else "Keep Mac awake", .header = true, .enabled = false };
    @memcpy(items[1..], kids);
    const b = w.title_view.getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    overlay.showMenuBelow(w.ns, w.title_view, buttonRect(b, .awake), true, items, w, menuPicked);
}

/// Why the Mac stays awake. Sleep can be off without MeowTerm: `pmset` was changed somewhere else.
fn awakeNote(buf: []u8) []const u8 {
    if (agents.awakeMode() != .off) return agents.awakeLine(buf);
    return "On, set by another app";
}

fn menuPicked(ctx: ?*anyopaque, tag: i64) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    switch (tag) {
        T_TERMINAL => commands.newTab(w),
        T_SETTINGS => settings.show(null),
        T_SHORTCUTS => settings.show(.shortcuts),
        T_BELL => notifications.toggle(w),
        T_PHONE => remoteui.show(w),
        T_HISTORY => agentbar.openHistory(w),
        T_USAGE => press(w, .usage),
        T_SIDEBAR, T_TOP => settings.commit("vertical-tabs", if (tag == T_SIDEBAR) "true" else "false"),
        T_OPEN => commands.openFolderDialog(),
        T_NEW_BOARD => boardui.newBoard(w),
        T_REOPEN => commands.reopen(w),
        T_AGENT...T_AGENT + 2 => _ = agents.startInNewTab(w, @fromBackingInt(@intCast(@as(u2, @intCast(tag - T_AGENT)))), null, null) catch {},
        T_AS => _ = agents.startInNewTab(w, .claude, null, null) catch {},
        T_AS + 1...T_AS + 8 => {
            const i: usize = @intCast(tag - T_AS - 1);
            _ = agents.openAccountTab(w, as_names[i][0..as_len[i]], false, false);
        },
        T_AWAKE...T_AWAKE + 5 => {
            const i: usize = @intCast(tag - T_AWAKE);
            if (agentbar.awake_names[i].len > 0) settings.commit("agent-stay-awake", agentbar.awake_names[i]);
        },
        T_LID_CLOSED => agents.toggleLidClosed(),
        else => {},
    }
}

// Names: the tooltips and what VoiceOver says

var tip_buf: [96]u8 = undefined;

fn nameOf(w: *Win, btn: Button, buf: []u8) []const u8 {
    var kb: [32]u8 = undefined;
    return switch (btn) {
        .new_tab => withKey(buf, "New tab", .new_tab, &kb),
        .side => withKey(buf, "Icons or names", .collapse_sidebar, &kb),
        .bell, .more => blk: {
            const name: []const u8 = if (btn == .bell) "Notifications" else "More";
            const n = notifications.unseen();
            break :blk if (unseenOn(btn)) std.fmt.bufPrint(buf, "{s}, {d} new", .{ name, n }) catch name else name;
        },
        .history => withKey(buf, "History", .history_toggle, &kb),
        .settings => withKey(buf, "Settings", .open_settings, &kb),
        .awake => blk: {
            var nb: [96]u8 = undefined;
            break :blk std.fmt.bufPrint(buf, "Keep Mac awake: {s}", .{if (awakeOn()) awakeNote(&nb) else "off"}) catch "Keep Mac awake";
        },
        .waiting => blk: {
            const c = agents.census();
            break :blk std.fmt.bufPrint(buf, "{d} need{s} you, {d} working", .{ c.needs_you, if (c.needs_you == 1) "s" else "", c.working }) catch "Agents";
        },
        .usage => blk: {
            const us = usageOf(w) orelse break :blk "Usage";
            var nb: [64]u8 = undefined;
            break :blk std.fmt.bufPrint(buf, "{s} usage {d:.0} percent", .{ agents.slotName(&nb, us.slot), us.frac * 100 }) catch "Usage";
        },
    };
}

fn withKey(buf: []u8, name: []const u8, action: keys.Action, kb: []u8) []const u8 {
    const t = keys.triggerFor(action) orelse return name;
    return std.fmt.bufPrint(buf, "{s} ({s})", .{ name, keys.formatTrigger(t, kb) }) catch name;
}

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    // The usage pill opens its own card.
    if (geometry.titleButtonAt(b.w, p.x, p.y)) |btn| return if (btn == .usage and isPill(btn)) null else nameOf(w, btn, &tip_buf);
    if (runtime.settings.vertical_tabs or w.side_state.editing != null) return null;
    const h = tabstrip.at(w, p, b.w) orelse return null;
    if (h.close) return "Close tab";
    return if (h.chip) (if (w.model.group(h.id)) |g| g.name else null) else sidebar.tabTip(w, h.id);
}

fn axLabel(_: u.Id, _: u.Sel) callconv(.c) u.Id {
    return u.str("Title bar").value;
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    const w = winOf(self) orelse return null;
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    sync(w, b.w, b.h);
    var out: std.ArrayList(a11y.Spec) = .empty;
    if (runtime.settings.vertical_tabs)
        out.append(a, .{ .role = a11y.roles.text, .label = sidebar.titleOf(w, w.model.active), .rect = .{ .x = b.w * 0.3, .y = 0, .w = b.w * 0.3, .h = b.h } }) catch return null
    else
        tabstrip.axSpecs(a, w, b.w, &out) catch return null;
    for (geometry.title_buttons) |btn| {
        const r = buttonRect(b, btn);
        if (r.w <= 0) continue;
        const lb = a.alloc(u8, 96) catch return null;
        out.append(a, .{ .role = a11y.roles.button, .label = nameOf(w, btn, lb), .rect = r, .ident = std.fmt.allocPrint(a, "title:{d}:{s}", .{ w.uid, @tagName(btn) }) catch "" }) catch return null;
    }
    return a11y.elements(u.obj(self), out.items);
}

/// "<window>:t<tab>", "<window>:g<group>" or "<window>:<button>".
fn axPress(rest: []const u8) void {
    var it = std.mem.splitScalar(u8, rest, ':');
    const w = window.byUid(std.fmt.parseInt(u64, it.next() orelse return, 10) catch return) orelse return;
    const what = it.next() orelse return;
    if (std.meta.stringToEnum(Button, what)) |btn| return press(w, btn);
    if (what.len < 2) return;
    const id = std.fmt.parseInt(@TypeOf(w.model.active), what[1..], 10) catch return;
    if (what[0] == 't') return commands.selectTab(w, id);
    const g = w.model.group(id) orelse return;
    w.model.setFolded(id, !g.folded);
    window.changed(w);
}
