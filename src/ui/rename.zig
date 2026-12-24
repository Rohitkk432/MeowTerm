//! Renaming a tab or a group in place, in every layout. The field sits in a view over the whole window, so a tab can grow while it
//! is renamed: a sidebar row widens over the terminal, a tab on top takes a wider slot, a group heading keeps its size. The box is as
//! wide as the text and follows the typing. Return or a click outside saves, Esc cancels.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const draw = @import("draw.zig");
const focus = @import("focus.zig");
const look = @import("look.zig");
const overlay = @import("overlay.zig");
const runtime = @import("../ghostty/runtime.zig");
const sidebar = @import("sidebar.zig");
const tabdraw = @import("tabdraw.zig");
const tabstrip = @import("tabstrip.zig");
const window = @import("window.zig");
const Win = window.Win;
const T = look.tab;
const z = look.z;

const Kind = enum { row, tab, heading };

pub const Edit = struct {
    view: objc.Object,
    field: objc.Object,
    is_group: bool,
    id: ws.Id,
    kind: Kind,
    /// The box's width: where it was when it last changed, where it goes, and since when (milliseconds).
    from: f64,
    to: f64,
    start: i64,
    ticking: bool = false,

    fn width(e: *const Edit) f64 {
        const t = std.math.clamp(@as(f64, @floatFromInt(u.nowMs() - e.start)) / grow_ms, 0, 1);
        const left = 1 - t;
        return e.from + (e.to - e.from) * (1 - left * left * left);
    }
};

const grow_ms: f64 = 120;
/// The field's text starts this far in, and the box's parts around the field.
const text_in: f64 = 7;
const row_pad: f64 = 8;
const row_right: f64 = 12;
const hint = "Return saves, Esc cancels";

var view_class: ?objc.Class = null;

pub fn of(w: *const Win, is_group: bool, id: ws.Id) bool {
    const e = w.side_state.editing orelse return false;
    return e.is_group == is_group and e.id == id;
}

/// How wide the renamed tab is on top right now, or null: the strip gives it this slot.
pub fn tabWidth(w: *const Win, id: ws.Id) ?f64 {
    if (!of(w, false, id)) return null;
    const e = &w.side_state.editing.?;
    return if (e.kind == .tab) e.width() else null;
}

/// Left edge of the field in the box.
fn fieldX(kind: Kind) f64 {
    return switch (kind) {
        .row => row_pad + T.tile + 8,
        .tab => 7 + T.tile_small + 6,
        .heading => 0,
    };
}

/// The field's width for a text `text_w` wide at 100 percent, then the box around it, never narrower than `least`.
pub fn boxWidth(kind: Kind, text_w: f64, least: f64) f64 {
    const f = text_w + T.rename_room;
    return @max(least, switch (kind) {
        .row => fieldX(.row) + std.math.clamp(f, T.rename_row_min, T.rename_row_max) + row_right,
        .tab => std.math.clamp(fieldX(.tab) + f + 6, T.rename_top_min, T.rename_top_max),
        .heading => 0,
    });
}

/// The place of the tab or heading in the window's content view, before it grows.
fn anchor(w: *Win, is_group: bool, id: ws.Id) ?struct { r: u.Rect, kind: Kind } {
    const toRoot = struct {
        fn f(win: *Win, v: objc.Object, r: u.Rect) u.Rect {
            return v.msgSend(u.Rect, "convertRect:toView:", .{ r, win.root.value });
        }
    }.f;
    if (!runtime.settings.vertical_tabs) {
        const r = (if (is_group) tabstrip.chipBox(w, id) else tabstrip.tabBox(w, id)) orelse return null;
        return .{ .r = toRoot(w, w.title_view, r), .kind = .tab };
    }
    if (!w.sidebar_visible) return null;
    sidebar.syncRows(w); // the row sizes may be those of another window
    const i = (if (is_group) sidebar.rowOfGroup(w, id) else sidebar.rowOfTab(w, id)) orelse return null;
    const r = toRoot(w, w.side, sidebar.rowRect(w, i));
    return .{ .r = r, .kind = if (is_group and !w.rail()) .heading else .row };
}

/// Where the box is now. The row's box is centred on the row and stays inside the window.
fn place(w: *Win, e: *const Edit) u.Rect {
    const root = w.root.getProperty(u.Rect, "bounds");
    // A tab that has no place of its own on screen (a hidden sidebar, a folded group) is renamed where the title is.
    const a = anchor(w, e.is_group, e.id) orelse return .{ .x = @min(z(look.title_row.lights_inset), root.w / 4), .y = root.h - w.reveal - z(look.title_row.h + T.top_h) / 2, .w = e.width(), .h = z(T.top_h) };
    const h = switch (e.kind) {
        .row => z(T.rename_row_h),
        .tab => z(T.top_h),
        .heading => a.r.h,
    };
    const wide = if (e.kind == .heading) a.r.w else @min(e.width(), root.w - 2 * z(look.space.panel_inset));
    return .{
        .x = std.math.clamp(a.r.x, 0, @max(0, root.w - wide - z(look.space.panel_inset))),
        .y = std.math.clamp(a.r.y + (a.r.h - h) / 2, 0, @max(0, root.h - h)),
        .w = wide,
        .h = h,
    };
}

fn textOf(e: *const Edit) []const u8 {
    return u.utf8(e.field.msgSend(objc.Object, "stringValue", .{}));
}

fn target(w: *Win, e: *const Edit) f64 {
    const tw = draw.textWidth(textOf(e), look.font.body * look.scale, .semibold) / look.scale;
    const least = if (e.kind == .row) (if (anchor(w, e.is_group, e.id)) |a| a.r.w / look.scale else 0) else 0;
    return boxWidth(e.kind, tw, least) * look.scale;
}

pub fn begin(w: *Win, is_group: bool, id: ws.Id, current: []const u8) void {
    if (w.side_state.editing != null) finish(w, true);
    if (runtime.settings.vertical_tabs and !w.sidebar_visible) {
        w.sidebar_visible = true;
        window.applySidebar(w);
    }
    if (runtime.settings.vertical_tabs) {
        // A tab in a folded group has no row until the group opens.
        if (!is_group and sidebar.rowOfTab(w, id) == null) if (w.model.groupOf(id)) |g| {
            w.model.setFolded(g, false);
            window.changed(w);
        };
        if (if (is_group) sidebar.rowOfGroup(w, id) else sidebar.rowOfTab(w, id)) |i| sidebar.revealRow(w, i);
    }
    const a = anchor(w, is_group, id);
    const cls = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTRename", "mt_win", .{
            .{ "isFlipped", flipped },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", swallow },
            .{ "controlTextDidChange:", textChanged },
            .{ "controlTextDidEndEditing:", textEnded },
            .{ "control:textView:doCommandBySelector:", command },
        }, null);
        break :blk view_class.?;
    };
    const none = u.Rect{ .x = 0, .y = 0, .w = 10, .h = 10 };
    const view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{none});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    const pal = window.palette;
    const field = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{none});
    field.msgSend(void, "setStringValue:", .{u.strn(current).value});
    field.msgSend(void, "setFont:", .{draw.roundedFont(look.font.body * look.scale, look.weight.medium).value});
    field.msgSend(void, "setTextColor:", .{draw.col(pal.text, 1).value});
    field.msgSend(void, "setDrawsBackground:", .{false});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setBordered:", .{false});
    field.msgSend(void, "setFocusRingType:", .{@as(u64, 1)}); // none: the box draws the ring
    field.msgSend(void, "setAccessibilityLabel:", .{u.str(if (is_group) "Group name. Return saves, Escape cancels" else "Tab name. Return saves, Escape cancels").value});
    const cell = field.getProperty(objc.Object, "cell");
    cell.msgSend(void, "setUsesSingleLineMode:", .{true});
    cell.msgSend(void, "setScrollable:", .{true});
    field.msgSend(void, "setDelegate:", .{view.value});
    view.msgSend(void, "addSubview:", .{field.value});
    field.msgSend(void, "release", .{}); // the view keeps it
    const start_w = if (a) |x| x.r.w else 0;
    w.side_state.editing = .{ .view = view, .field = field, .is_group = is_group, .id = id, .kind = if (a) |x| x.kind else .tab, .from = start_w, .to = start_w, .start = 0 };
    const e = &w.side_state.editing.?;
    if (e.kind == .row) {
        view.msgSend(void, "setWantsLayer:", .{true});
        const l = view.getProperty(objc.Object, "layer");
        l.msgSend(void, "setMasksToBounds:", .{false});
        l.msgSend(void, "setShadowOpacity:", .{@as(f32, if (pal.is_light) 0.18 else 0.45)});
        l.msgSend(void, "setShadowRadius:", .{z(12)});
        l.msgSend(void, "setShadowOffset:", .{u.Size{ .w = 0, .h = -z(6) }});
    }
    w.root.msgSend(void, "addSubview:", .{view.value});
    grow(w);
    focus.editor(field);
    // The field editor is now first responder; select its text without asking the field again.
    w.ns.getProperty(objc.Object, "firstResponder").msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
    sidebar.redraw(w);
}

/// The text changed: the box goes to its new width.
fn grow(w: *Win) void {
    const e = &(w.side_state.editing orelse return);
    const to = target(w, e);
    e.from = if (overlay.reduceMotion()) to else e.width();
    e.to = to;
    e.start = u.nowMs();
    relayout(w);
    if (e.from != to and !e.ticking) {
        e.ticking = true;
        u.onMainAfter(16, @ptrFromInt(w.uid), tick);
    }
}

fn tick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    const e = &(w.side_state.editing orelse return);
    relayout(w);
    if (@as(f64, @floatFromInt(u.nowMs() - e.start)) < grow_ms) return u.onMainAfter(16, ctx, tick);
    e.ticking = false;
}

/// Puts the box over its tab again: the width, the scroll position or the window changed.
pub fn relayout(w: *Win) void {
    const e = &(w.side_state.editing orelse return);
    if (!runtime.settings.vertical_tabs) {
        tabstrip.reveal(w);
        w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    }
    const r = place(w, e);
    e.view.msgSend(void, "setFrame:", .{r});
    const f = fieldRect(e.kind, r.w, r.h);
    // One line of text, centred in the 24 high box that `drawRect` draws.
    const line = @ceil(look.font.body * look.scale * 1.32);
    e.field.msgSend(void, "setFrame:", .{u.Rect{ .x = f.x + z(text_in - 2), .y = f.y + (f.h - line) / 2, .w = @max(0, f.w - 2 * z(text_in - 2)), .h = line }});
    e.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn fieldRect(kind: Kind, w: f64, h: f64) u.Rect {
    const x = z(fieldX(kind));
    return switch (kind) {
        .row => .{ .x = x, .y = z(8), .w = @max(0, w - x - z(row_right)), .h = z(T.field_h) },
        .tab => .{ .x = x, .y = (h - z(T.field_h)) / 2, .w = @max(0, w - x - z(5)), .h = z(T.field_h) },
        .heading => .{ .x = 1, .y = (h - z(T.head_field_h)) / 2, .w = w - 2, .h = z(T.head_field_h) },
    };
}

fn winOf(self: u.Id) ?*Win {
    const p = u.obj(self).getInstanceVariable("mt_win").value;
    if (p == null) return null;
    const w: *Win = @ptrCast(@alignCast(p));
    return if (w.dead) null else w;
}

fn flipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn swallow(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const e = &(w.side_state.editing orelse return);
    if (e.view.value != self) return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    if (e.kind != .heading) {
        const looks = tabdraw.Looks.of(&runtime.settings);
        var fb: sidebar.FaceBuf = .{};
        var t = (if (e.is_group) null else sidebar.faceOf(w, e.id, &fb)) orelse tabdraw.Tab{ .title = "", .tile = .{ .symbol = "folder" } };
        t.renaming = true;
        t.open = true;
        t.hover = false;
        if (e.kind == .row) tabdraw.row(t, .{ .rows = .two_lines, .state = looks.state, .needs = looks.needs }, b, pal, look.scale, 0) else tabdraw.top(t, .{ .state = looks.state, .needs = looks.needs }, b, pal, look.scale, 0);
    }
    const f = fieldRect(e.kind, b.w, b.h);
    draw.fillRound(f, z(5), pal.background, 1);
    draw.strokeRound(f, z(5), pal.accent, 1, 1.5);
    if (e.kind == .row) draw.textMid(hint, f.x + z(text_in), f.y + f.h + z(3 + 7), f.w, z(look.font.label), pal.secondary, .regular);
}

/// True when `p` (window coordinates) is on the box. `window` ends the edit for a press anywhere else.
pub fn holds(w: *Win, p: u.Point) bool {
    const e = w.side_state.editing orelse return false;
    const f = e.view.getProperty(u.Rect, "frame");
    const q = w.root.msgSend(u.Point, "convertPoint:fromView:", .{ p, @as(?*anyopaque, null) });
    return q.x >= f.x and q.x < f.x + f.w and q.y >= f.y and q.y < f.y + f.h;
}

pub fn finish(w: *Win, commit: bool) void {
    const e = w.side_state.editing orelse return;
    w.side_state.editing = null;
    if (commit) save(w, &e);
    e.field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    e.view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, null)));
    e.view.msgSend(void, "removeFromSuperview", .{});
    // Ends the +1 of `alloc` in `begin`; autorelease, so the field outlives the editor that is still resigning.
    e.view.msgSend(void, "autorelease", .{});
    // The editor is still resigning; the model change and focus return follow right after.
    u.onMainAfter(0, @ptrFromInt(w.uid), after);
}

/// An unchanged name is not saved, so a tab that follows its program keeps following it. An empty name gives a tab its automatic
/// title back and leaves a group as it was.
fn save(w: *Win, e: *const Edit) void {
    const s = std.mem.trim(u8, textOf(e), " \t");
    if (e.is_group) {
        if (s.len > 0) w.model.renameGroup(e.id, s) catch {};
    } else if (!std.mem.eql(u8, s, sidebar.titleOf(w, e.id))) w.model.setUserTitle(e.id, s) catch {};
}

fn after(ctx: ?*anyopaque) callconv(.c) void {
    window.changed(window.byUid(@intFromPtr(ctx)) orelse return);
}

fn textChanged(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winOf(self)) |w| grow(w);
}

fn textEnded(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (winOf(self)) |w| finish(w, true);
}

fn command(self: u.Id, _: u.Sel, _: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const w = winOf(self) orelse return false;
    if (!std.mem.eql(u8, std.mem.span(objc.c.sel_getName(sel)), "cancelOperation:")) return false;
    finish(w, false);
    return true;
}

test "the box is as wide as the text, inside its limits" {
    const e = std.testing.expectEqual;
    // Tile and padding are 44 left of a row's field and 12 right of it.
    try e(@as(f64, 44 + 210 + 12), boxWidth(.row, 20, 0));
    try e(@as(f64, 44 + 300 + 12), boxWidth(.row, 270, 0));
    try e(@as(f64, 44 + 380 + 12), boxWidth(.row, 900, 0));
    // A wide sidebar's row is never made smaller.
    try e(@as(f64, 352), boxWidth(.row, 20, 352));
    try e(T.rename_top_min, boxWidth(.tab, 20, 0));
    try e(T.rename_top_max, boxWidth(.tab, 900, 0));
}
