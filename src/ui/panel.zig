//! The bottom terminal panel (R3, after the reference design's Terminal/TerminalPanel*.swift): a window-level strip
//! under the tab content with its own shells. The model is `ws.Window.panel`; each shell is a pane
//! whose surface lives in `Win.column`, above this view. The view draws the header (title and the
//! buttons), the shell list at the right (from two shells on), and the sash on top.
//! The decisions (heights, hit areas) are arithmetic in geometry.zig.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const geometry = @import("geometry.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const agentbar = @import("agentbar.zig");
const focus = @import("focus.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

var view_class: ?objc.Class = null;

pub fn create(w: *Win) objc.Object {
    const class = view_class orelse blk: {
        view_class = u.defineClass("NSView", "MTPanelView", "mt_win", .{
            .{ "isFlipped", isFlipped },
            .{ "acceptsFirstMouse:", acceptsFirstMouse },
            .{ "drawRect:", drawRect },
            .{ "mouseDown:", mouseDown },
            .{ "rightMouseDown:", rightMouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "scrollWheel:", scrollWheel },
            .{ "mouseExited:", mouseExited },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "resetCursorRects", cursorRects },
            .{ "controlTextDidEndEditing:", textDidEnd },
            .{ "control:textView:doCommandBySelector:", doCommand },
        }, null);
        break :blk view_class.?;
    };
    const view = class.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 }});
    view.setInstanceVariable("mt_win", objc.Object.fromId(@as(u.Id, @ptrCast(w))));
    view.msgSend(void, "setHidden:", .{true});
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
    return if (w.dead) null else w;
}

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirstMouse(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

pub fn redraw(w: *Win) void {
    w.panel_view.msgSend(void, "setNeedsDisplay:", .{true});
}

// Layout

/// Panel height for a column `avail` tall: 0 when the panel is hidden or has no shell.
pub fn heightFor(w: *Win, avail: f64) f64 {
    const p = &w.model.panel;
    if (!p.visible or p.shells.items.len == 0) return 0;
    const configured = if (p.height > 0) p.height else runtime.settings.panel_height;
    return geometry.panelHeight(avail, configured, p.maximized);
}

/// Sizes the tab container, the panel view and the shell surfaces inside the column.
pub fn layoutColumn(w: *Win) void {
    const b = w.column.getProperty(u.Rect, "bounds");
    const ph = heightFor(w, b.h);
    const x0: f64 = 0;
    const cw = @max(b.w - x0, 1);
    // The agent strip sits between the tab content and the bottom panel.
    const strip_h = agentbar.heightFor(w);
    w.agent_height = strip_h;
    w.agent_view.msgSend(void, "setHidden:", .{strip_h == 0});
    if (strip_h > 0) w.agent_view.msgSend(void, "setFrame:", .{u.Rect{ .x = x0, .y = ph, .w = cw, .h = strip_h }});
    w.container.msgSend(void, "setFrame:", .{u.Rect{ .x = x0, .y = ph + strip_h, .w = cw, .h = @max(b.h - ph - strip_h, 0) }});
    w.panel_view.msgSend(void, "setHidden:", .{ph == 0});
    if (ph > 0) w.panel_view.msgSend(void, "setFrame:", .{u.Rect{ .x = x0, .y = 0, .w = cw, .h = ph }});
    window.layout(w);
    // the reference design insets the terminal 16 from the sides, 6 under the header and 4 above the bottom, and gives the list
    // (from two shells on) its own column. `t` is top-down in the panel; the column is bottom-up.
    const t = geometry.panelTerm(cw, ph, w.model.panel.shells.items.len);
    const term = u.Rect{ .x = x0 + t.x, .y = ph - t.y - t.h, .w = t.w, .h = t.h };
    for (w.model.panel.shells.items) |sh| {
        const s = w.surfaces.get(sh.pane.id) orelse continue;
        if (ph == 0 or sh.pane.id != w.model.panel.active) {
            s.setVisible(false);
            continue;
        }
        const have = s.view.getProperty(u.Rect, "frame");
        if (have.x != term.x or have.y != term.y or have.w != term.w or have.h != term.h) s.view.msgSend(void, "setFrame:", .{term});
        s.setVisible(true);
    }
    redraw(w);
}

// Actions. Each changes the model, then `window.changed` makes everything follow.

fn cwdForNew(w: *Win) ?[]const u8 {
    if (w.model.folder) |f| return f;
    if (w.model.active != 0) return w.model.activeCwd(w.model.active);
    return null;
}

pub fn newShell(w: *Win) void {
    _ = w.model.newShell(cwdForNew(w)) catch |e| return u.log("panel: new shell failed: {s}", .{@errorName(e)});
    w.panel_focus = true;
    window.changed(w);
}

/// Ctrl+`: shows the panel (with a first shell when there is none) or hides it.
pub fn toggle(w: *Win) void {
    const p = &w.model.panel;
    if (p.shells.items.len == 0) return newShell(w);
    p.visible = !p.visible;
    w.panel_focus = p.visible;
    window.changed(w);
}

pub fn hide(w: *Win) void {
    w.model.panel.visible = false;
    w.panel_focus = false;
    window.changed(w);
}

pub fn maximize(w: *Win) void {
    w.model.panel.maximized = !w.model.panel.maximized;
    window.changed(w);
}

pub fn select(w: *Win, pane: ws.Id) void {
    if (w.model.panelShell(pane) == null) return;
    w.model.panel.active = pane;
    w.panel_focus = true;
    window.changed(w);
}

const ShellReq = struct { uid: u64, pane: ws.Id };

/// Deleting a shell ends its process, so a running one asks first (inside the window, overlay kit).
pub fn deleteShell(w: *Win, pane: ws.Id) void {
    if (w.surfaces.get(pane)) |s| {
        if (s.needsConfirm()) {
            const req = gpa.create(ShellReq) catch return;
            req.* = .{ .uid = w.uid, .pane = pane };
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            var work: std.ArrayList(@import("../model/closewords.zig").Work) = .empty;
            @import("commands.zig").workIn(w, &.{pane}, arena.allocator(), &work);
            var bb: [300]u8 = undefined;
            return overlay.ask(w.ns, .{ .title = "Close this terminal?", .body = @import("../model/closewords.zig").body(&bb, work.items, false), .buttons = &.{} }, "Keep open", "Close", true, req, deleteConfirmed, deleteDeclined);
        }
    }
    removeShell(w, pane);
}

fn deleteDeclined(ctx: ?*anyopaque) void {
    gpa.destroy(@as(*ShellReq, @ptrCast(@alignCast(ctx.?))));
}

fn deleteConfirmed(ctx: ?*anyopaque) void {
    const req: *ShellReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(req);
    if (window.byUid(req.uid)) |w| removeShell(w, req.pane);
}

/// Without a question: the shell exited by itself.
pub fn removeShell(w: *Win, pane: ws.Id) void {
    if (!w.model.closeShell(pane)) return;
    if (w.model.panel.shells.items.len == 0) w.panel_focus = false;
    window.changed(w);
}

fn z(v: f64) f64 {
    return look.z(v);
}

fn isRenaming(w: *const Win) bool {
    const e = editing orelse return false;
    return e.uid == w.uid;
}

/// A shell whose process ended but whose panel entry is still there.
fn hasExited(w: *Win, id: ws.Id) bool {
    const s = w.surfaces.get(id) orelse return false;
    return s.handle != null and s.processExited();
}

fn headerOf(w: *Win, width: f64) geometry.PanelHeader {
    const p = &w.model.panel;
    const fs = z(look.font.label);
    const ew: f64 = if (hasExited(w, p.active)) draw.textWidth("Exited", fs, .regular) else 0;
    return geometry.panelHeader(width, draw.textWidth("Terminal", fs, .regular), draw.textWidth(w.model.shellTitle(p.active), fs, .regular), ew, isRenaming(w));
}

/// An inline rename of the active shell, in the header where the title is; the dialog is
/// the fallback when the header has no room for a field.
pub fn renameActive(w: *Win) void {
    const id = w.model.panel.active;
    if (w.model.panelShell(id) == null) return;
    if (editing != null) finishEdit(false);
    const b = w.panel_view.getProperty(u.Rect, "bounds");
    const h = geometry.panelHeader(b.w, draw.textWidth("Terminal", z(look.font.label), .regular), 0, 0, true);
    if (!w.model.panel.visible or h.title_w < z(60)) return renameDialog(w, id);
    const fh = z(look.panel.rename_h);
    const frame = u.Rect{ .x = h.title_x, .y = (z(look.panel.header_h) - fh) / 2, .w = h.title_w, .h = fh };
    const pal = window.palette;
    const field = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    field.msgSend(void, "setStringValue:", .{u.strn(w.model.shellTitle(id)).value});
    field.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.label)}).value});
    field.msgSend(void, "setTextColor:", .{draw.col(pal.text, 1).value});
    field.msgSend(void, "setBackgroundColor:", .{draw.col(pal.surface_raised, 1).value});
    field.msgSend(void, "setDrawsBackground:", .{true});
    field.msgSend(void, "setBezeled:", .{false});
    field.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
    field.msgSend(void, "setDelegate:", .{w.panel_view.value});
    if (runtime.settings.inline_rename) draw.styleInlineField(field, pal, z(look.font.label), true);
    w.panel_view.msgSend(void, "addSubview:", .{field.value});
    editing = .{ .field = field, .uid = w.uid, .pane = id };
    redraw(w);
    focus.editor(field);
}

const Edit = struct { field: objc.Object, uid: u64, pane: ws.Id };
var editing: ?Edit = null;

fn finishEdit(commit: bool) void {
    const e = editing orelse return;
    editing = null;
    const name = u.utf8(e.field.msgSend(objc.Object, "stringValue", .{}));
    if (commit) if (window.byUid(e.uid)) |w| {
        w.model.renameShell(e.pane, name) catch {};
    };
    e.field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    e.field.msgSend(void, "removeFromSuperview", .{});
    // The editor is still resigning; focus returns and the view follows right after.
    u.onMain(@ptrFromInt(e.uid), afterEdit);
}

fn afterEdit(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    window.changed(w);
}

fn textDidEnd(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    finishEdit(true);
}

fn doCommand(_: u.Id, _: u.Sel, _: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    if (std.mem.eql(u8, std.mem.span(u.objc.c.sel_getName(sel)), "cancelOperation:")) {
        finishEdit(false);
        return true;
    }
    return false;
}

fn renameDialog(w: *Win, id: ws.Id) void {
    const req = gpa.create(ShellReq) catch return;
    req.* = .{ .uid = w.uid, .pane = id };
    overlay.prompt(w.ns, "Rename Terminal", "An empty name shows the shell's own title again.", w.model.shellTitle(id), req, renameDone);
}

fn renameDone(ctx: ?*anyopaque, text: ?[]const u8) void {
    const req: *ShellReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(req);
    const name = text orelse return;
    const w = window.byUid(req.uid) orelse return;
    w.model.renameShell(req.pane, name) catch return;
    window.changed(w);
}

// Context menu: Rename…, and Use Default Name while a custom name is set

const T_RENAME: i64 = 1;
const T_DEFAULT: i64 = 2;
var menu_req: ShellReq = .{ .uid = 0, .pane = 0 };

fn showShellMenu(w: *Win, view: objc.Object, at: u.Point, pane: ws.Id) void {
    const sh = w.model.panelShell(pane) orelse return;
    menu_req = .{ .uid = w.uid, .pane = pane };
    var buf: [2]overlay.Item = undefined;
    buf[0] = .{ .title = "Rename\u{2026}", .tag = T_RENAME };
    var n: usize = 1;
    if (sh.name != null) {
        buf[1] = .{ .title = "Use Default Name", .tag = T_DEFAULT };
        n = 2;
    }
    overlay.showMenu(w.ns, view, at, buf[0..n], null, menuPicked);
}

fn menuPicked(_: ?*anyopaque, tag: i64) void {
    const w = window.byUid(menu_req.uid) orelse return;
    switch (tag) {
        T_RENAME => {
            if (w.model.panel.active != menu_req.pane) select(w, menu_req.pane);
            renameActive(w);
        },
        T_DEFAULT => {
            w.model.renameShell(menu_req.pane, "") catch return;
            window.changed(w);
        },
        else => {},
    }
}

// Hover state: what the pointer is over, for the window that owns it

const Hot = union(enum) { none, sash, btn: geometry.PanelButton, row: usize, row_close: usize };
var hot: Hot = .none;
var hot_uid: u64 = 0;

fn hotOf(w: *const Win) Hot {
    return if (hot_uid == w.uid) hot else .none;
}

fn sameHot(a: Hot, b: Hot) bool {
    return std.meta.eql(a, b);
}

/// What is under `p` (panel view coordinates).
fn hitAt(w: *Win, width: f64, p: u.Point) Hot {
    const n = w.model.panel.shells.items.len;
    if (p.y < z(look.panel.sash_grab)) return .sash;
    if (geometry.panelButtonAt(headerOf(w, width), isRenaming(w), p.x, p.y)) |b| return .{ .btn = b };
    if (geometry.panelRowAt(width, p.x, p.y, n, w.panel_scroll)) |i| {
        const r = geometry.panelRowRect(width, i, w.panel_scroll);
        return if (p.x >= geometry.panelRowClose(r.x, r.w)) .{ .row_close = i } else .{ .row = i };
    }
    return .none;
}

// Drawing

/// the reference design `IconButton`: 28 square, `toolHover` fill under the pointer, the glyph secondary (or `tint` when hot).
fn iconButton(name: [:0]const u8, x: f64, y: f64, h: f64, is_hot: bool, hover_tint: ?theme.Color) void {
    const pal = window.palette;
    const side = z(look.panel.button);
    if (is_hot) draw.fillRound(.{ .x = x, .y = y, .w = side, .h = h }, z(look.radius.control), pal.surface_hover, look.alpha.tool_hover);
    const tint = if (is_hot) (hover_tint orelse pal.secondary) else pal.secondary;
    draw.symbolAt(name, x + side / 2, y + h / 2, z(look.font.body), look.weight.regular, tint, 1);
}

fn drawRect(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const w = winOf(self) orelse return;
    const pal = window.palette;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const p = &w.model.panel;
    const cur = hotOf(w);
    const hdr = z(look.panel.header_h);
    draw.fillRect(b, pal.background, 1);
    // The sash: a hairline in the middle of its 6 point strip, the accent line under the pointer.
    const sy = @floor(z(look.panel.sash_grab) / 2);
    if (cur == .sash) draw.fillRect(.{ .x = 0, .y = sy, .w = b.w, .h = 1 }, pal.accent, look.alpha.line) else draw.fillRect(.{ .x = 0, .y = sy, .w = b.w, .h = 1 }, pal.text, look.alpha.border);
    // Header: "Terminal", the title with its pencil, "Exited"; at the right plus, maximise, hide, a rule and the trash.
    const h = headerOf(w, b.w);
    const fs = z(look.font.label);
    draw.textMid("Terminal", h.label_x, hdr / 2, h.title_x - h.label_x, fs, pal.secondary, .regular);
    const renaming = isRenaming(w);
    if (!renaming) {
        draw.textCut(w.model.shellTitle(p.active), .middle, h.title_x, hdr / 2, h.title_w, fs, pal.text);
        iconButton("pencil", h.pencil_x, (hdr - z(look.panel.button)) / 2, z(look.panel.button), cur == .btn and cur.btn == .rename, null);
    }
    if (hasExited(w, p.active)) draw.textMid("Exited", h.exited_x, hdr / 2, z(look.panel.exited_w), fs, pal.tertiary, .regular);
    const by = (hdr - z(look.panel.button)) / 2;
    iconButton("plus", h.plus_x, by, z(look.panel.button), cur == .btn and cur.btn == .new, null);
    iconButton(if (p.maximized) "arrow.down.right.and.arrow.up.left" else "arrow.up.left.and.arrow.down.right", h.max_x, by, z(look.panel.button), cur == .btn and cur.btn == .maximize, null);
    iconButton("chevron.down", h.hide_x, by, z(look.panel.button), cur == .btn and cur.btn == .close, null);
    // Closing ends the shell: last, past a rule (1 x 18), red only under the pointer.
    draw.fillRect(.{ .x = h.rule_x, .y = (hdr - z(look.panel.rule_h)) / 2, .w = 1, .h = z(look.panel.rule_h) }, pal.text, look.alpha.border);
    iconButton("trash", h.trash_x, by, z(look.panel.button), cur == .btn and cur.btn == .delete, pal.danger);
    // The shell list at the right, from two shells on.
    if (p.shells.items.len < 2) return;
    const lx = b.w - z(look.panel.list_w);
    draw.fillRect(.{ .x = lx - 1, .y = hdr, .w = 1, .h = b.h - hdr }, pal.text, look.alpha.border);
    // The rows scroll under the header: kept to the list's area.
    w.panel_scroll = std.math.clamp(w.panel_scroll, 0, geometry.panelListMax(b.h, p.shells.items.len));
    draw.saveState();
    defer draw.restoreState();
    u.rectClip(.{ .x = lx, .y = hdr, .w = b.w - lx, .h = @max(0, b.h - hdr) });
    for (p.shells.items, 0..) |sh, i| {
        const r = geometry.panelRowRect(b.w, i, w.panel_scroll);
        if (r.y > b.h) break;
        if (r.y + r.h < hdr) continue;
        const active = sh.pane.id == p.active;
        const row_hot = (cur == .row and cur.row == i) or (cur == .row_close and cur.row_close == i);
        if (active) draw.fillRound(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }, z(look.radius.control), pal.surface, 1);
        const tint = if (active) pal.text else pal.secondary;
        const ix = r.x + z(look.space.sm);
        draw.symbolAt("terminal", ix + z(look.panel.symbol) / 2, r.y + r.h / 2, z(look.panel.symbol), look.weight.regular, tint, 1);
        const tx = ix + z(look.panel.symbol) + z(look.space.sm);
        const cx = geometry.panelRowClose(r.x, r.w);
        draw.textCut(w.model.shellTitle(sh.pane.id), .middle, tx, r.y + r.h / 2, @max(cx - z(look.space.xs) - tx, 0), fs, tint);
        // The close mark shows on the hovered and the selected row.
        if (row_hot or active) iconButton("xmark", cx, r.y, r.h, cur == .row_close and cur.row_close == i, null);
    }
}

// Mouse

fn localPoint(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

/// The wheel over the shell list scrolls it.
fn scrollWheel(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const n = w.model.panel.shells.items.len;
    if (n < 2 or localPoint(self, ev).x < b.w - z(look.panel.list_w)) return;
    w.panel_scroll = std.math.clamp(w.panel_scroll - u.obj(ev).getProperty(f64, "scrollingDeltaY"), 0, geometry.panelListMax(b.h, n));
    // The row under the pointer changed with the scroll.
    hot = hitAt(w, b.w, localPoint(self, ev));
    hot_uid = w.uid;
    redraw(w);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const now = hitAt(w, u.obj(self).getProperty(u.Rect, "bounds").w, localPoint(self, ev));
    if (hot_uid == w.uid and sameHot(hot, now)) return;
    hot = now;
    hot_uid = w.uid;
    redraw(w);
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (hot_uid != w.uid or hot == .none) return;
    hot = .none;
    redraw(w);
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = localPoint(self, ev);
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    switch (hitAt(w, width, p)) {
        .sash => {
            // the reference design: a double click on the sash gives back the automatic height.
            if (u.obj(ev).getProperty(i64, "clickCount") >= 2) {
                w.model.panel.height = 0;
                w.model.panel.maximized = false;
                layoutColumn(w);
                return window.save();
            }
            w.panel_drag = true;
        },
        .btn => |btn| switch (btn) {
            .rename => renameActive(w),
            .new => newShell(w),
            .maximize => maximize(w),
            .delete => deleteShell(w, w.model.panel.active),
            .close => hide(w),
        },
        .row => |i| select(w, w.model.panel.shells.items[i].pane.id),
        .row_close => |i| deleteShell(w, w.model.panel.shells.items[i].pane.id),
        .none => {},
    }
}

fn rightMouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    const p = localPoint(self, ev);
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    switch (hitAt(w, width, p)) {
        .row, .row_close => |i| showShellMenu(w, u.obj(self), p, w.model.panel.shells.items[i].pane.id),
        else => {
            // The title in the header carries the same menu.
            const h = headerOf(w, width);
            if (!isRenaming(w) and p.y < z(look.panel.header_h) and p.x >= h.title_x and p.x < h.title_x + h.title_w) showShellMenu(w, u.obj(self), p, w.model.panel.active);
        },
    }
}

fn tooltipFor(self: u.Id, p: u.Point) ?[]const u8 {
    const w = winOf(self) orelse return null;
    const width = u.obj(self).getProperty(u.Rect, "bounds").w;
    switch (hitAt(w, width, p)) {
        .btn => |b| return switch (b) {
            .rename => "Rename terminal",
            .new => "New terminal (\u{2303}\u{21E7}`)",
            .maximize => if (w.model.panel.maximized) "Restore terminal size" else "Maximize terminal",
            .close => "Hide terminal (\u{2303}`)",
            .delete => "Close terminal",
        },
        .row => |i| return w.model.shellTitle(w.model.panel.shells.items[i].pane.id),
        .row_close => return "Close terminal",
        else => {
            const h = headerOf(w, width);
            if (!isRenaming(w) and p.y < z(look.panel.header_h) and p.x >= h.title_x and p.x < h.title_x + h.title_w) return w.model.shellTitle(w.model.panel.active);
            return null;
        },
    }
}

fn mouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (!w.panel_drag) return;
    // The pointer in column coordinates: its height above the column's bottom edge is the new panel height.
    const pt = w.column.msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    const avail = w.column.getProperty(u.Rect, "bounds").h;
    w.model.panel.height = geometry.panelHeight(avail, pt.y, false);
    w.model.panel.maximized = false;
    layoutColumn(w);
}

fn mouseUp(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const w = winOf(self) orelse return;
    if (!w.panel_drag) return;
    w.panel_drag = false;
    window.save();
}

fn cursorRects(self: u.Id, _: u.Sel) callconv(.c) void {
    const v = u.obj(self);
    const b = v.getProperty(u.Rect, "bounds");
    const cursor = u.cls("NSCursor").msgSend(objc.Object, "resizeUpDownCursor", .{});
    v.msgSend(void, "addCursorRect:cursor:", .{ u.Rect{ .x = 0, .y = 0, .w = b.w, .h = look.z(look.panel.sash_grab) }, cursor.value });
}
