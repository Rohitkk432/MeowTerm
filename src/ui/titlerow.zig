//! The 40 point title row across the top of a window (M1, after the reference design's WorkspaceView title row): the
//! traffic lights sit at its left, `plus` (New Tab) and the cog (Settings) at its right. Empty space
//! drags the window, and a double click on it zooms the window (M4). Sizes are in look.zig and the
//! button arithmetic in geometry.zig.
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
const tabstrip = @import("tabstrip.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const history_ui = @import("historyui.zig");
const boardui = @import("boardui.zig");
const Win = window.Win;

var view_class: ?objc.Class = null;

pub const State = struct { hover: ?geometry.TitleButton = null, strip: tabstrip.State = .{} };

pub fn create(w: *Win, width: f64) objc.Object {
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTTitleRow", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "mouseDownCanMoveWindow", canMove },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "scrollWheel:", scrollWheel },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseExited:", mouseExited },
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
    overlay.registerTooltip(view, tooltipFor);
    return view;
}

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    if (w.dead) return null;
    geometry.setFullScreen(w.fullscreen);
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

/// The sidebar shows the + while it is expanded.
pub fn plusInSidebar(w: *const Win) bool {
    return runtime.settings.vertical_tabs and w.sidebar_visible and !w.collapsed;
}

/// Right-click on a + button: New Tab and New Board.
pub fn plusMenu(w: *Win, view: objc.Object, p: u.Point) void {
    const items = [_]overlay.Item{ .{ .title = "New Tab", .tag = T_NEW_TAB }, .{ .title = "New Board", .tag = T_NEW_BOARD } };
    overlay.showMenu(w.ns, view, p, &items, w, menuPicked);
}

pub fn redraw(w: *Win) void {
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
}


/// The folder's name, between the cog and the Stay Awake button (the reference design draws it after the cog, 12 pt secondary, cut in
/// the middle, `layoutPriority(-1)`: it gives way to the buttons and the strip). Null when nothing fits.
const Label = struct { r: u.Rect, name: []const u8, path: []const u8 };

/// Works the row out for this window and width: the strip's width, then the room the name gets, and tells the
/// geometry both, so every button's place is right for the draw, the clicks and the tooltips that follow.
pub fn sync(w: *Win, width: f64, h: f64) ?Label {
    geometry.setFullScreen(w.fullscreen);
    geometry.setPlusInSidebar(plusInSidebar(w));
    var span: f64 = 0;
    if (!runtime.settings.vertical_tabs) {
        const d = tabstrip.compute(w, width);
        span = (if (d.strip.name > 0) d.strip.name + z(look.strip.gap) else 0) + d.strip.visible + (if (d.strip.overflows) z(look.strip.gap + look.strip.overflow) else 0);
    }
    geometry.setTitleLayout(span, 0);
    const path = w.model.folder orelse runtime.defaultFolder() orelse return null;
    const name = std.fs.path.basename(path);
    if (name.len == 0) return null;
    const room = geometry.labelRoom(width);
    const avail = room.right - room.left;
    if (avail < z(40)) return null;
    const tw = @min(draw.textWidth(name, z(look.font.label), .regular) + 2, avail);
    geometry.setTitleLayout(span, tw);
    return .{ .r = .{ .x = room.right - tw, .y = (h - z(look.font.label + 5)) / 2, .w = tw, .h = z(look.font.label + 5) }, .name = name, .path = path };
}

const z = look.z;

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    draw.fillRect(b, pal.background, 1);
    const lab = sync(w, b.w, b.h);
    // R7: the tabs sit in the row when the Settings switch "Vertical tabs" is off.
    if (!runtime.settings.vertical_tabs) tabstrip.drawStrip(w, b);
    if (lab) |l| draw.textCut(l.name, .middle, l.r.x, l.r.y + l.r.h / 2, l.r.w, z(look.font.label), pal.secondary);
    const size = look.z(look.title_row.button);
    const top = (b.h - size) / 2;
    inline for (.{ geometry.TitleButton.new_tab, geometry.TitleButton.settings, geometry.TitleButton.history, geometry.TitleButton.awake }) |btn| {
        const x = geometry.titleButtonX(b.w, btn);
        const hot = w.title_state.hover != null and w.title_state.hover.? == btn;
        // the reference design: the clock stays in the hover look while History is open.
        const open = btn == .history and history_ui.isOpen(w);
        // Hover fill is `Theme.surface`, whole (NewTabButton, SettingsButton, HistoryButton, StayAwakeButton).
        const shown = !(btn == .new_tab and plusInSidebar(w));
        if (shown and (hot or open)) draw.fillRound(.{ .x = x, .y = top, .w = size, .h = size }, look.z(look.radius.control), pal.surface, 1);
        const name: [:0]const u8 = switch (btn) {
            .new_tab => "plus",
            .settings => "gearshape",
            .history => "clock",
            .awake => if (agents.awake_state == .holding) "cup.and.heat.waves" else "cup.and.saucer",
        };
        // The cup is faint while off, secondary while it holds, the text colour on hover (StayAwakeButton.swift:27).
        const tint = if (btn == .awake and !hot) (if (agents.awake_state == .holding) pal.secondary else pal.tertiary) else if (hot or open) pal.text else pal.secondary;
        if (shown) draw.symbolAt(name, x + size / 2, top + size / 2, look.z(look.title_row.symbol), look.weight.medium, tint, 1);
        // Paused for the battery: the warning point at the top trailing corner, 6 wide, 3 in.
        if (btn == .awake and agents.awake_state == .paused) draw.fillDot(x + size - z(6), top + z(6), z(6), pal.warning);
    }
}

fn pointOf(self: u.Id, event: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(event).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    _ = sync(w, width, u.obj(self).getProperty(u.Rect, "bounds").h);
    if (geometry.titleButtonAt(width, p.x, p.y)) |btn| {
        switch (btn) {
            .new_tab => commands.newTab(w),
            .settings => settings.show(null),
            .history => agentbar.openHistory(w),
            .awake => agents.cycleAwake(),
        }
        return;
    }
    const clicks = u.obj(event).getProperty(i64, "clickCount");
    if (!runtime.settings.vertical_tabs) {
        const b = u.obj(self).getProperty(u.Rect, "bounds");
        if (tabstrip.down(w, p, b.h, b.w, clicks)) return;
    }
    // Empty space: a double click zooms the window, a press drags it.
    if (clicks >= 2) {
        w.ns.msgSend(void, "performZoom:", .{@as(?*anyopaque, null)});
    } else {
        w.ns.msgSend(void, "performWindowDragWithEvent:", .{event});
    }
}

fn mouseDragged(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    _ = tabstrip.dragged(w, pointOf(self, event), b.h, b.w);
}

fn mouseUp(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    _ = tabstrip.up(w, pointOf(self, event), b.h, b.w);
}

const T_NEW_TAB = 1;
const T_NEW_BOARD = 2;
const T_AWAKE = 100;

fn menuPicked(ctx: ?*anyopaque, tag: i64) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    switch (tag) {
        T_NEW_TAB => commands.newTab(w),
        T_NEW_BOARD => boardui.newBoard(w),
        T_AWAKE...T_AWAKE + 5 => {
            const i: usize = @intCast(tag - T_AWAKE);
            if (agentbar.awake_names[i].len > 0) settings.commit("agent-stay-awake", agentbar.awake_names[i]);
        },
        else => {},
    }
}

fn rightMouseDown(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    _ = sync(w, b.w, b.h);
    if (geometry.titleButtonAt(b.w, p.x, p.y)) |btn| switch (btn) {
        // the reference design: right-click the plus for New Tab and New Board, the cup for its modes.
        .new_tab => {
            return plusMenu(w, u.obj(self), p);
        },
        .awake => {
            var items: [6]overlay.Item = undefined;
            var tb: [2][48]u8 = undefined;
            agentbar.awakeItems(&items, &tb, T_AWAKE);
            return overlay.showMenu(w.ns, u.obj(self), p, &items, w, menuPicked);
        },
        else => return,
    };
    if (runtime.settings.vertical_tabs) return;
    _ = tabstrip.rightDown(w, p, b.h, b.w);
}

fn scrollWheel(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (runtime.settings.vertical_tabs) return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const ev = u.obj(event);
    _ = tabstrip.scroll(w, pointOf(self, event), ev.getProperty(f64, "scrollingDeltaX"), ev.getProperty(f64, "scrollingDeltaY"), b.w);
}

fn mouseMoved(self: u.Id, _: u.Sel, event: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = pointOf(self, event);
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    _ = sync(w, width, u.obj(self).getProperty(u.Rect, "bounds").h);
    if (!runtime.settings.vertical_tabs) _ = tabstrip.moved(w, p, u.obj(self).getProperty(u.Rect, "bounds").h, width);
    const h = geometry.titleButtonAt(width, p.x, p.y);
    if (h != w.title_state.hover) {
        w.title_state.hover = h;
        redraw(w);
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    w.title_state.hover = null;
    tabstrip.exited(w);
    redraw(w);
}

var awake_tip: [96]u8 = undefined;

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const width = b.w;
    const w0 = winOf(self) orelse return null;
    const lab = sync(w0, width, b.h);
    const btn = geometry.titleButtonAt(width, p.x, p.y) orelse {
        const w = w0;
        if (lab) |l| if (p.x >= l.r.x and p.x < l.r.x + l.r.w and p.y >= l.r.y and p.y < l.r.y + l.r.h) return l.path;
        if (runtime.settings.vertical_tabs) return null;
        return tabstrip.tooltip(w, p, b.h, width);
    };
    // The words of the reference design's `.help` on each button.
    return switch (btn) {
        .new_tab => "New tab (⌘T)",
        .settings => "Settings (⌥⌘,)",
        .history => "History",
        .awake => agents.awakeLine(&awake_tip),
    };
}
