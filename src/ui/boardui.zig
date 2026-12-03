//! The chrome of a board tab (R6, after Kore's Board/BoardView.swift and BoardMenus.swift): an overlay on
//! the tab container that draws each section's header (colour swatch, name, + and ⋯), each tile's header (its
//! title and ⋯), the dashed outline of an empty slot with its + and ×, and a ring on the active tile. The
//! tiles themselves are the terminals and files of `Win.surfaces` and `Win.files`; the layout is
//! `model/panes.zig`. Clicks that hit no control fall through to the tile below.
//! A tile moves by its header (drop on a tile's ring splits it, its middle swaps, a section takes it, the
//! tab's edge makes a section), snaps and steps by density, and every layout step can be undone (⌘Z).
//! shortcut: tiles are cards in a section with 1 point dividers, not Kore's 8 point gaps; a card shows the live
//! terminal like a full tile (Kore shows a summary), only a chip (under 64 points tall) is header only; the
//! drop shows Kore's ghost of the result (the moved tile's place filled, the tile it lands on outlined).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const ws = @import("../model/workspace.zig");
const panes = @import("../model/panes.zig");
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const commands = @import("commands.zig");
const files = @import("files.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const boardlayout = @import("../model/boardlayout.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;
const B = look.board;

const Hit = union(enum) {
    none,
    sec_name: ws.Id,
    sec_add: ws.Id,
    sec_menu: ws.Id,
    tile_menu: ws.Id,
    tile_head: ws.Id,
    slot_add: ws.Id,
    slot_close: ws.Id,
    slot_body: ws.Id,
};

const Rename = struct { section: ws.Id, field: objc.Object };

/// A header drag in progress: it starts after `drag_start` points.
const Drag = struct { pane: ws.Id, from: u.Point, active: bool = false, zone: ?boardlayout.Zone = null, pre: ?boardlayout.Preview = null };

/// A strip tab dragged over the board: where it would land and the ghost of the result (Kore `BoardModel.incoming`).
const Incoming = struct { zone: boardlayout.Zone, pre: ?boardlayout.Preview, tab: ws.Id };

/// A grip pulled apart: the room it opens.
pub const RoomShown = struct { rect: panes.Rect, opens: bool };

pub const Ui = struct {
    uid: u64,
    view: objc.Object,
    tab: ws.Id = 0,
    secs: std.ArrayList(panes.SectionRect) = .empty,
    tiles: std.ArrayList(panes.Placed) = .empty,
    zoomed: ?ws.Id = null,
    hover: Hit = .none,
    /// The section whose header the pointer is in (its buttons show then), as Kore's `hovered` on the header.
    hover_sec: ws.Id = 0,
    /// The section whose + or ... menu was opened last; its buttons stay while that menu is open (R9, Kore's menu keeps
    /// the header's buttons shown).
    menu_sec: ws.Id = 0,
    rename: ?Rename = null,
    drag: ?Drag = null,
    incoming: ?Incoming = null,
    /// The snap label of a divider being dragged, and the room of a grip being pulled.
    tick: ?boardlayout.Tick = null,
    room: ?RoomShown = null,
    /// What a menu in flight acts on.
    target_section: ws.Id = 0,
    target_pane: ws.Id = 0,
    menu_tabs: std.ArrayList(ws.Id) = .empty,
    menu_sections: std.ArrayList(ws.Id) = .empty,
};

var view_class: ?objc.Class = null;
var field_delegate: ?objc.Object = null;

fn pal() theme.Palette {
    return window.palette;
}

fn z(v: f64) f64 {
    return look.z(v);
}

fn uiOf(self: u.Id) ?*Ui {
    const p = u.obj(self).getInstanceVariable("mt_ptr").value;
    if (p == null) return null;
    return @ptrCast(@alignCast(p));
}

fn winOf(ui: *Ui) ?*Win {
    return window.byUid(ui.uid);
}

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn yesArg(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// The overlay for a window, made on first use and added to the tab container.
pub fn create(w: *Win) ?*Ui {
    if (view_class == null) {
        view_class = u.defineClass("NSView", "MTBoard", "mt_ptr", .{
            .{ "isFlipped", yes },
            .{ "drawRect:", drawRect },
            .{ "hitTest:", hitTest },
            .{ "mouseDown:", mouseDown },
            .{ "mouseMoved:", mouseMoved },
            .{ "mouseDragged:", mouseDragged },
            .{ "mouseUp:", mouseUp },
            .{ "mouseExited:", mouseExited },
            .{ "acceptsFirstMouse:", yesArg },
        }, null);
        field_delegate = u.defineClass("NSObject", "MTBoardField", null, .{
            .{ "control:textView:doCommandBySelector:", fieldCommand },
            .{ "controlTextDidEndEditing:", fieldEnded },
        }, null).msgSend(objc.Object, "new", .{});
    }
    const ui = gpa.create(Ui) catch return null;
    const b = w.container.getProperty(u.Rect, "bounds");
    const view = view_class.?.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{b});
    view.msgSend(void, "setAutoresizingMask:", .{@as(u64, 2 | 16)});
    ui.* = .{ .uid = w.uid, .view = view };
    view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, @ptrCast(ui))));
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x01 | 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    view.msgSend(void, "setHidden:", .{true});
    w.container.msgSend(void, "addSubview:", .{view.value});
    return ui;
}

pub fn destroy(w: *Win) void {
    const ui = w.board orelse return;
    w.board = null;
    if (ui.rename) |r| {
        r.field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
        r.field.msgSend(void, "removeFromSuperview", .{});
    }
    ui.view.setInstanceVariable("mt_ptr", objc.Object.fromId(@as(u.Id, null)));
    ui.view.msgSend(void, "removeFromSuperview", .{});
    ui.secs.deinit(gpa);
    ui.tiles.deinit(gpa);
    ui.menu_tabs.deinit(gpa);
    ui.menu_sections.deinit(gpa);
    gpa.destroy(ui);
}

/// The layout of the active board: where the sections and the tiles are (top-down, container coordinates).
pub fn update(w: *Win, tab: ws.Id, secs: []const panes.SectionRect, tiles: []const panes.Placed) void {
    if (w.board == null) w.board = create(w);
    const ui = w.board orelse return;
    ui.tab = tab;
    ui.secs.clearRetainingCapacity();
    ui.secs.appendSlice(gpa, secs) catch {};
    ui.tiles.clearRetainingCapacity();
    ui.tiles.appendSlice(gpa, tiles) catch {};
    ui.view.msgSend(void, "setHidden:", .{false});
    // Above the surfaces and the file views, below the dividers' grab areas.
    const subs = w.container.getProperty(objc.Object, "subviews");
    const last = subs.msgSend(u.Id, "lastObject", .{});
    if (last != ui.view.value) w.container.msgSend(void, "addSubview:positioned:relativeTo:", .{ ui.view.value, @as(i64, 1), @as(?*anyopaque, null) });
    ui.view.msgSend(void, "setNeedsDisplay:", .{true});
    placeField(ui);
}

/// The active tab is not a board.
pub fn clear(w: *Win) void {
    const ui = w.board orelse return;
    if (ui.rename != null) endRename(ui, false);
    ui.tab = 0;
    ui.zoomed = null;
    ui.view.msgSend(void, "setHidden:", .{true});
}

pub fn zoomedPane(w: *Win) ?ws.Id {
    const ui = w.board orelse return null;
    return ui.zoomed;
}

pub fn redraw(w: *Win) void {
    if (w.board) |ui| ui.view.msgSend(void, "setNeedsDisplay:", .{true});
}

// Geometry

fn headerRect(r: u.Rect) u.Rect {
    return .{ .x = r.x, .y = r.y, .w = r.w, .h = z(B.header) };
}

/// A header button, `from_right` places in from the trailing edge, `margin` away from it: a section header
/// keeps `Space.lg`, a tile header `Space.sm` (Kore `padding(.trailing, ...)`, `BoardTiles.swift:204,587`).
fn btnRectAt(area: u.Rect, from_right: usize, h: f64, margin: f64) u.Rect {
    const s = z(B.header_button);
    return .{ .x = area.x + area.w - margin - @as(f64, @floatFromInt(from_right + 1)) * s - @as(f64, @floatFromInt(from_right)) * z(look.space.xs), .y = area.y + (h - s) / 2, .w = s, .h = s };
}

fn btnRect(area: u.Rect, from_right: usize, h: f64) u.Rect {
    return btnRectAt(area, from_right, h, z(look.space.md));
}

fn secBtn(area: u.Rect, from_right: usize, h: f64) u.Rect {
    return btnRectAt(area, from_right, h, z(look.space.lg));
}

fn tileBtn(area: u.Rect, h: f64) u.Rect {
    return btnRectAt(area, 0, h, z(look.space.sm));
}

fn tileHeader(r: u.Rect) u.Rect {
    return .{ .x = r.x, .y = r.y, .w = r.w, .h = z(B.tile_header) };
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn toRect(r: panes.Rect) u.Rect {
    return .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h };
}

/// The name's box: after the swatch when the section has one (`HStack(spacing: Space.sm)`), up to the buttons.
fn nameRect(ui: *Ui, sec: panes.SectionRect) u.Rect {
    const h = headerRect(toRect(sec.rect));
    var x = h.x + z(look.space.xl);
    if (swatchOf(ui, sec.id) != 0) x += z(B.swatch) + z(look.space.sm);
    return .{ .x = x, .y = h.y, .w = @max(h.w - (x - h.x) - 2 * z(B.header_button) - z(look.space.xs) - z(look.space.lg) - z(look.space.md), 20), .h = h.h };
}

fn swatchOf(ui: *Ui, id: ws.Id) u8 {
    const w = winOf(ui) orelse return 0;
    const t = w.model.tab(ui.tab) orelse return 0;
    return (t.panes.findSection(id) orelse return 0).swatch;
}

/// Kore `SectionView.count`: the section's tiles, a slot not counted ("3").
fn tileCount(ui: *Ui, t: anytype, sec: panes.SectionRect) usize {
    var n: usize = 0;
    for (ui.tiles.items) |tl| {
        if (!boardlayout.centreIn(sec.rect, tl.rect)) continue;
        if (t.panes.find(tl.pane)) |pn| if (pn.kind != .slot) {
            n += 1;
        };
    }
    return n;
}

fn paneOf(w: *Win, ui: *Ui, id: ws.Id) ?*panes.Pane {
    const t = w.model.tab(ui.tab) orelse return null;
    return t.panes.find(id);
}

fn hitAt(w: *Win, ui: *Ui, p: u.Point) Hit {
    if (ui.rename != null) return .none;
    for (ui.tiles.items) |t| {
        const r = toRect(t.rect);
        if (!inRect(r, p)) continue;
        const pane = paneOf(w, ui, t.pane) orelse continue;
        if (pane.kind == .slot) {
            const close = btnRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = z(B.header) }, 0, z(B.header));
            if (inRect(close, p)) return .{ .slot_close = t.pane };
            const add = slotAddRect(r);
            if (inRect(add, p)) return .{ .slot_add = t.pane };
            return .{ .slot_body = t.pane };
        }
        const head = tileHeader(r);
        if (inRect(head, p)) {
            if (inRect(tileBtn(head, head.h), p)) return .{ .tile_menu = t.pane };
            return .{ .tile_head = t.pane };
        }
    }
    for (ui.secs.items) |s| {
        const h = headerRect(toRect(s.rect));
        if (!inRect(h, p)) continue;
        if (inRect(secBtn(h, 0, h.h), p)) return .{ .sec_menu = s.id };
        if (inRect(secBtn(h, 1, h.h), p)) return .{ .sec_add = s.id };
        if (inRect(nameRect(ui, s), p)) return .{ .sec_name = s.id };
    }
    return .none;
}

fn slotAddRect(r: u.Rect) u.Rect {
    const s = z(B.slot_button);
    return .{ .x = r.x + (r.w - s) / 2, .y = r.y + (r.h - s) / 2, .w = s, .h = s };
}

fn pointIn(self: u.Id, p: u.Point) u.Point {
    const sv = u.obj(self).getProperty(u.Id, "superview");
    if (sv == null) return p;
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ p, sv });
}

fn hitTest(self: u.Id, _: u.Sel, p: u.Point) callconv(.c) u.Id {
    const ui = uiOf(self) orelse return null;
    const w = winOf(ui) orelse return null;
    if (u.obj(self).getProperty(bool, "isHidden")) return null;
    // The inline name field is a subview and takes its own clicks.
    if (ui.rename) |r| {
        const local = pointIn(self, p);
        if (inRect(r.field.getProperty(u.Rect, "frame"), local)) return r.field.value;
    }
    const local = pointIn(self, p);
    return if (hitAt(w, ui, local) == .none) null else self;
}

// Drawing

fn swatchColor(n: u8, p: theme.Palette) ?theme.Color {
    return switch (n) {
        1 => p.accent.mix(0.35, p.text),
        2 => p.accent,
        3 => p.accent.mix(0.35, p.background),
        4 => p.accent.mix(0.6, p.background),
        5 => p.secondary,
        else => null,
    };
}

fn drawRect(self: u.Id, sel: u.Sel, rect: u.Rect) callconv(.c) void {
    drawBoard(self, sel, rect);
    if (uiOf(self)) |ui| drawZone(ui, pal());
}

fn drawBoard(self: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const ui = uiOf(self) orelse return;
    const w = winOf(ui) orelse return;
    const t = w.model.tab(ui.tab) orelse return;
    const p = pal();
    const fs = z(look.font.label);
    for (ui.secs.items) |s| {
        const sec = t.panes.findSection(s.id) orelse continue;
        const r = toRect(s.rect);
        const h = headerRect(r);
        const cy = h.y + h.h / 2;
        draw.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }, p.background, 1);
        var x = h.x + z(look.space.xl);
        if (swatchColor(sec.swatch, p)) |c| {
            draw.fillRound(.{ .x = x, .y = cy - z(B.swatch) / 2, .w = z(B.swatch), .h = z(B.swatch) }, z(look.radius.glyph), c, 1);
            x += z(B.swatch) + z(look.space.sm);
        }
        const nr = nameRect(ui, s);
        // Kore: the name is `Chrome.label` semibold in the text colour, the count after it in secondary digits.
        var nw: f64 = 0;
        if (ui.rename == null or ui.rename.?.section != s.id) {
            nw = @min(nr.w, draw.textWidth(sec.name, fs, .semibold) + 2);
            draw.textMid(sec.name, x, cy, nw, fs, p.text, .semibold);
        } else nw = nr.w;
        var cb: [16]u8 = undefined;
        const count = std.fmt.bufPrint(&cb, "{d}", .{tileCount(ui, t, s)}) catch "";
        const cx = x + nw + z(look.space.sm);
        if (cx + draw.textWidth(count, z(look.font.caption), .digits) < nr.x + nr.w) draw.textMid(count, cx, cy, z(40), z(look.font.caption), p.secondary, .digits);
        // The buttons show while the pointer is in the header (Kore `.opacity(hovered.value ? 1 : 0)`).
        if (ui.hover_sec == s.id or (ui.menu_sec == s.id and overlay.menuOpen(w.ns))) {
            drawButton(secBtn(h, 0, h.h), "ellipsis", ui.hover == .sec_menu and ui.hover.sec_menu == s.id, p);
            drawButton(secBtn(h, 1, h.h), "plus", ui.hover == .sec_add and ui.hover.sec_add == s.id, p);
        }
    }
    const active = if (t.panes.find(t.active_pane)) |_| t.active_pane else 0;
    for (ui.tiles.items) |tile| {
        const pane = t.panes.find(tile.pane) orelse continue;
        const r = toRect(tile.rect);
        if (pane.kind == .slot) {
            const hot = ui.hover == .slot_body and ui.hover.slot_body == tile.pane or ui.hover == .slot_add and ui.hover.slot_add == tile.pane;
            draw.strokeDashed(.{ .x = r.x + 2, .y = r.y + 2, .w = r.w - 4, .h = r.h - 4 }, z(look.radius.control), p.text, if (hot) 0.38 else 0.22, 1, B.slot_dash_on, B.slot_dash_off);
            const add = slotAddRect(r);
            drawButton(add, "plus", ui.hover == .slot_add and ui.hover.slot_add == tile.pane, p);
            const close = btnRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = z(B.header) }, 0, z(B.header));
            drawButton(close, "xmark", ui.hover == .slot_close and ui.hover.slot_close == tile.pane, p);
        } else {
            const head = tileHeader(r);
            draw.fillRect(head, p.surface, 1);
            const cy = head.y + head.h / 2;
            const sym: [:0]const u8 = if (pane.kind == .file) "doc.text" else "terminal";
            // Kore `TileHeader`: leading `Space.lg`, the mark at `Size.logoTab` (14), `Space.md`, then the title.
            const mark = z(look.sidebar.mark_box);
            draw.symbolAt(sym, head.x + z(look.space.lg) + mark / 2, cy, z(look.sidebar.mark_symbol), look.weight.regular, p.text, 1);
            const tx = head.x + z(look.space.lg) + mark + z(look.space.md);
            var tb: [200]u8 = undefined;
            const title = tileTitle(pane, &tb);
            const menu = tileBtn(head, head.h);
            const room = @max(0, menu.x - tx - z(look.space.sm));
            const chip = isChip(tile.rect);
            // A chip is the header alone: its title, then where the shell is (Kore's chip shows the latest line).
            const tw = if (chip) @min(room, draw.textWidth(title, z(look.font.body), .medium) + 2) else room;
            draw.textMid(title, tx, cy, tw, z(look.font.body), p.text, .medium);
            if (chip and room - tw > z(40)) if (pane.cwd) |cwd| draw.textMid(cwd, tx + tw + z(look.space.md), cy, room - tw - z(look.space.md), fs, p.secondary, .regular);
            if (pane.dirty) draw.fillDot(menu.x - z(look.space.md), cy, z(6), p.text);
            // Kore: the menu shows while the header is hovered or the tile has the focus.
            const over = (ui.hover == .tile_head and ui.hover.tile_head == tile.pane) or (ui.hover == .tile_menu and ui.hover.tile_menu == tile.pane);
            if (over or tile.pane == active) drawButton(menu, "ellipsis", ui.hover == .tile_menu and ui.hover.tile_menu == tile.pane, p);
        }
        // The tile being dragged is dimmed under the drop zone.
        if (ui.drag) |d| if (d.active and d.pane == tile.pane) draw.fillRect(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }, p.background, 0.6);
        if (tile.pane == active and ui.secs.items.len > 0) draw.strokeRound(.{ .x = r.x, .y = r.y, .w = r.w, .h = r.h }, 0, p.accent, 0.45, 1); // square tiles, square ring (N17)
    }
}

fn drawZone(ui: *Ui, p: theme.Palette) void {
    if (ui.drag) |d| if (d.active) {
        if (d.zone) |zone| drawGhost(ui, p, d.pre, zone, d.pane);
    };
    if (ui.incoming) |inc| drawGhost(ui, p, inc.pre, inc.zone, 0);
    if (ui.room) |r| drawRoom(r, p);
    if (ui.tick) |*t| drawLabel(t.text(), t.x, t.y, p);
}

/// A drag's small accent label on the board's ground (Kore `DragLabel`).
fn drawLabel(text: []const u8, cx: f64, cy: f64, p: theme.Palette) void {
    const fs = z(look.font.caption);
    const tw = draw.textWidth(text, fs, .regular);
    const pad = z(look.space.xs);
    draw.fillRound(.{ .x = cx - tw / 2 - pad, .y = cy - fs / 2 - 3, .w = tw + 2 * pad, .h = fs + 6 }, z(look.radius.chip), p.background, 1);
    draw.textMid(text, cx - tw / 2, cy, tw + 2, fs, p.accent, .regular);
}

fn drawRoom(r: RoomShown, p: theme.Palette) void {
    const rect = toRect(r.rect);
    if (rect.w > 0 and rect.h > 0) draw.strokeDashed(rect, z(look.radius.panel), if (r.opens) p.accent else p.text, if (r.opens) 0.6 else 0.22, 1, B.slot_dash_on, B.slot_dash_off);
    drawLabel("Room", rect.x + rect.w / 2, rect.y + rect.h / 2, p);
}

/// The ghost of the result (Kore `DropPreviewView`): the moved tile's place filled and named, the tile it lands on
/// outlined where it will be, and the tile it lands on dimmed where it is.
fn drawGhost(ui: *Ui, p: theme.Palette, pre: ?boardlayout.Preview, zone: boardlayout.Zone, moving: ws.Id) void {
    const w = winOf(ui) orelse return;
    const t = w.model.tab(ui.tab) orelse return;
    const radius = z(look.radius.panel);
    const pv = pre orelse {
        draw.fillRound(toRect(zone.rect), radius, p.accent, 0.14);
        draw.strokeRound(toRect(zone.rect), radius, p.accent, 0.6, look.stroke.emphasis);
        return;
    };
    if (pv.target) |tid| {
        for (ui.tiles.items) |tl| if (tl.pane == tid) draw.fillRect(toRect(tl.rect), p.background, 0.65);
        if (pv.target_place) |tp| if (t.panes.find(tid)) |tpane| {
            const r = toRect(tp);
            draw.strokeDashed(r, radius, p.accent, 0.6, look.stroke.emphasis, B.slot_dash_on, B.slot_dash_off);
            var tb: [200]u8 = undefined;
            ghostName(r, tpane, tileTitle(tpane, &tb), p.secondary);
        };
    }
    const r = toRect(pv.incoming);
    draw.fillRound(r, radius, p.accent, 0.14);
    draw.strokeRound(r, radius, p.accent, 0.6, look.stroke.emphasis);
    if (moving != 0) {
        if (t.panes.find(moving)) |mp| {
            var tb: [200]u8 = undefined;
            ghostName(r, mp, tileTitle(mp, &tb), p.text);
        }
    } else if (ui.incoming) |inc| {
        const title = w.model.displayTitle(inc.tab);
        ghostNameText(r, "terminal", title, p.text);
    }
}

fn ghostName(r: u.Rect, pane: *const panes.Pane, title: []const u8, c: theme.Color) void {
    ghostNameText(r, if (pane.kind == .file) "doc.text" else "terminal", title, c);
}

/// A mark and a name, centred in `r`, in medium weight (Kore's body medium).
fn ghostNameText(r: u.Rect, sym: [:0]const u8, title: []const u8, c: theme.Color) void {
    const fs = z(look.font.body);
    const icon = z(look.space.xxl);
    const gap = z(look.space.sm);
    const room = @max(0, r.w - 2 * z(look.space.md) - icon - gap);
    const tw = @min(room, draw.textWidth(title, fs, .medium) + 2);
    const total = icon + gap + tw;
    const x = r.x + (r.w - total) / 2;
    const cy = r.y + r.h / 2;
    draw.symbolAt(sym, x + icon / 2, cy, fs, look.weight.regular, c, 1);
    draw.textMid(title, x + icon + gap, cy, tw, fs, c, .medium);
}

fn tileTitle(pane: *const panes.Pane, buf: []u8) []const u8 {
    if (pane.kind == .file) return std.fs.path.basename(pane.path orelse "File");
    if (pane.title) |t| if (t.len > 0) return t;
    if (pane.cwd) |c| if (c.len > 0) return std.fs.path.basename(c);
    _ = buf;
    return "Terminal";
}

fn drawButton(r: u.Rect, symbol: [:0]const u8, hot: bool, p: theme.Palette) void {
    if (hot) draw.fillRound(r, z(look.radius.chip), p.surface_hover, look.alpha.tool_hover);
    draw.symbolAt(symbol, r.x + r.w / 2, r.y + r.h / 2, z(look.font.label), look.weight.regular, if (hot) p.text else p.secondary, 1);
}

// Mouse

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn hitEql(a: Hit, b: Hit) bool {
    return std.meta.eql(a, b);
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const ui = uiOf(self) orelse return;
    const w = winOf(ui) orelse return;
    const pt = pointOf(self, ev);
    const h = hitAt(w, ui, pt);
    var sec: ws.Id = 0;
    for (ui.secs.items) |sr| if (inRect(headerRect(toRect(sr.rect)), pt)) {
        sec = sr.id;
    };
    if (!hitEql(h, ui.hover) or sec != ui.hover_sec) {
        ui.hover = h;
        ui.hover_sec = sec;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseExited(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const ui = uiOf(self) orelse return;
    ui.hover = .none;
    ui.hover_sec = 0;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
}

fn mouseDragged(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const ui = uiOf(self) orelse return;
    const w = winOf(ui) orelse return;
    const d = if (ui.drag) |*x| x else return;
    const p = pointOf(self, ev);
    if (!d.active) {
        if (@abs(p.x - d.from.x) < z(look.board.drag_start) and @abs(p.y - d.from.y) < z(look.board.drag_start)) return;
        d.active = true;
    }
    const b = u.obj(self).getProperty(u.Rect, "bounds");
    const was = d.zone;
    d.zone = boardlayout.dropAt(p.x, p.y, b.w, b.h, ui.tiles.items, ui.secs.items, d.pane);
    if (!std.meta.eql(was, d.zone)) {
        // The would-be board is solved once per zone, not per pointer move.
        d.pre = null;
        if (d.zone) |zn| if (w.model.tab(ui.tab)) |t| {
            d.pre = boardlayout.preview(&t.panes, zn.drop, d.pane, .{ .x = 0, .y = 0, .w = b.w, .h = b.h });
        };
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseUp(self: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    const ui = uiOf(self) orelse return;
    const d = ui.drag orelse return;
    ui.drag = null;
    u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    if (!d.active) return;
    const w = winOf(ui) orelse return;
    const zone = d.zone orelse return;
    const moved = w.model.moveTile(ui.tab, d.pane, zone.drop) catch |e| return u.log("board move failed: {s}", .{@errorName(e)});
    if (moved) window.changed(w);
}

/// ⌃⌘= and ⌃⌘−, or a double click on a header (`to` null: card and full swap): one density step of a tile.
pub fn stepDensityOf(w: *Win, tab: ws.Id, pane: ws.Id, to: ?boardlayout.Density) void {
    const ui = w.board orelse return;
    _ = activeBoard(w) orelse return;
    var rect: ?panes.Rect = null;
    for (ui.tiles.items) |t| if (t.pane == pane) {
        rect = t.rect;
    };
    const r = rect orelse return;
    const now = boardlayout.densityOf(r.w, r.h);
    const want = to orelse if (now == .full) boardlayout.Density.card else .full;
    const t = w.model.tab(tab) orelse return;
    var placed: std.ArrayList(panes.Placed) = .empty;
    defer placed.deinit(gpa);
    var divs: std.ArrayList(panes.Divider) = .empty;
    defer divs.deinit(gpa);
    var secs: std.ArrayList(panes.SectionRect) = .empty;
    defer secs.deinit(gpa);
    const b = w.container.getProperty(u.Rect, "bounds");
    t.panes.layoutBoard(.{ .x = 0, .y = 0, .w = b.w, .h = b.h }, &placed, &divs, &secs) catch return;
    const ch = boardlayout.densityChange(divs.items, r, want) orelse return;
    w.model.stepBegin(tab);
    boardlayout.apply(divs.items[ch.idx].node, ch.ratio, ch.pin);
    w.model.stepEnd(tab);
    window.changed(w);
}

/// ⌃⌘ arrows (and ⇧ for the section's): the focused tile's boundary on that side moves to the next snap point.
pub fn moveBoundary(w: *Win, side: panes.Side, sections: bool) void {
    const t = activeBoard(w) orelse return;
    const ui = w.board orelse return;
    var rect: ?panes.Rect = null;
    if (sections) {
        if (t.panes.sectionOf(t.active_pane)) |sec| for (ui.secs.items) |s| if (s.id == sec.id) {
            rect = s.rect;
        };
    } else for (ui.tiles.items) |tl| if (tl.pane == t.active_pane) {
        rect = tl.rect;
    };
    const r = rect orelse return;
    var placed: std.ArrayList(panes.Placed) = .empty;
    defer placed.deinit(gpa);
    var divs: std.ArrayList(panes.Divider) = .empty;
    defer divs.deinit(gpa);
    var secs: std.ArrayList(panes.SectionRect) = .empty;
    defer secs.deinit(gpa);
    const b = w.container.getProperty(u.Rect, "bounds");
    t.panes.layoutBoard(.{ .x = 0, .y = 0, .w = b.w, .h = b.h }, &placed, &divs, &secs) catch return;
    const ch = boardlayout.keyBoundary(divs.items, r, side, sections) orelse return;
    w.model.stepBegin(t.id);
    boardlayout.apply(divs.items[ch.idx].node, ch.ratio, ch.pin);
    w.model.stepEnd(t.id);
    window.changed(w);
}

/// ⌥⇧⌘ arrows: the focused tile trades places with its neighbour that way.
pub fn swapActive(w: *Win, side: panes.Side) void {
    const t = activeBoard(w) orelse return;
    const next = (t.panes.directional(t.active_pane, side) catch return) orelse return;
    const ok = w.model.moveTile(t.id, t.active_pane, .{ .swap = next }) catch return;
    if (ok) window.changed(w);
}

/// ⌘Z and ⇧⌘Z while a board is the tab.
pub fn undo(w: *Win, forward: bool) void {
    const t = activeBoard(w) orelse return;
    if (ui_rename_active(w)) return;
    const r = w.model.boardUndo(t.id, forward) catch return;
    if (r == .undone) {
        if (w.board) |ui| ui.zoomed = null;
        window.changed(w);
    }
}

fn ui_rename_active(w: *Win) bool {
    const ui = w.board orelse return false;
    return ui.rename != null;
}

/// The density one step up or down from the tile's now; null when the tile is not on the board.
pub fn nextDensity(w: *Win, pane: ws.Id, up: bool) ?boardlayout.Density {
    const ui = w.board orelse return null;
    _ = activeBoard(w) orelse return null;
    for (ui.tiles.items) |t| if (t.pane == pane) {
        const now = boardlayout.densityOf(t.rect.w, t.rect.h);
        const next = boardlayout.stepDensity(now, up);
        return if (next == now) null else next;
    };
    return null;
}

/// Density of a tile now, for the layout (a chip hides its terminal).
pub fn isChip(r: panes.Rect) bool {
    return boardlayout.densityOf(r.w, r.h) == .chip;
}

/// The snap label of the divider being dragged (null when it lets go).
pub fn setTick(w: *Win, tick: ?boardlayout.Tick) void {
    const ui = w.board orelse return;
    ui.tick = tick;
    ui.view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The room of a grip being pulled (null when it lets go).
pub fn setRoom(w: *Win, room: ?RoomShown) void {
    const ui = w.board orelse return;
    ui.room = room;
    ui.view.msgSend(void, "setNeedsDisplay:", .{true});
}

fn titlePoint(src: objc.Object, ui: *Ui, p: u.Point) u.Point {
    return ui.view.msgSend(u.Point, "convertPoint:fromView:", .{ p, src.value });
}

/// A strip or sidebar tab dragged at `p` (coordinates of `src`, the view it is dragged in): over the board it shows the ghost of where it would land.
/// True while the pointer is over the board.
pub fn incomingHover(w: *Win, tab: ws.Id, src: objc.Object, p: u.Point) bool {
    const ui = w.board orelse return false;
    if (ui.tab == 0 or ui.rename != null) return false;
    const t = w.model.tab(ui.tab) orelse return false;
    const lp = titlePoint(src, ui, p);
    const b = ui.view.getProperty(u.Rect, "bounds");
    if (lp.y < 0 or lp.y > b.h or lp.x < 0 or lp.x > b.w) return incomingClear(w);
    const zone = boardlayout.dropAt(lp.x, lp.y, b.w, b.h, ui.tiles.items, ui.secs.items, 0) orelse return incomingClear(w);
    if (ui.incoming) |inc| if (inc.tab == tab and std.meta.eql(inc.zone.drop, zone.drop)) return true;
    ui.incoming = .{ .zone = zone, .pre = boardlayout.preview(&t.panes, zone.drop, null, .{ .x = 0, .y = 0, .w = b.w, .h = b.h }), .tab = tab };
    ui.view.msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

/// The ghost goes. Always false, for `incomingHover`'s early returns.
pub fn incomingClear(w: *Win) bool {
    const ui = w.board orelse return false;
    if (ui.incoming != null) {
        ui.incoming = null;
        ui.view.msgSend(void, "setNeedsDisplay:", .{true});
    }
    return false;
}

/// A strip or sidebar tab let go at `p` (a point of `src`): onto the board where the ghost showed. False when it was not over the board.
pub fn incomingDrop(w: *Win, tab: ws.Id, src: objc.Object, p: u.Point) bool {
    const ui = w.board orelse return false;
    if (ui.tab == 0) return false;
    const inc = ui.incoming;
    _ = incomingClear(w);
    const lp = titlePoint(src, ui, p);
    const b = ui.view.getProperty(u.Rect, "bounds");
    if (lp.y < 0 or lp.y > b.h) return false;
    const zone = boardlayout.dropAt(lp.x, lp.y, b.w, b.h, ui.tiles.items, ui.secs.items, 0) orelse (inc orelse return false).zone;
    w.model.attachTabAt(tab, ui.tab, zone.drop) catch |e| {
        u.log("board attach failed: {s}", .{@errorName(e)});
        return false;
    };
    window.changed(w);
    return true;
}

const Act = enum(i64) { new_terminal = 1, open_file, attach, rename, swatch, split_right, split_down, remove_section, move_to, zoom, own_tab, remove_tile, merge, density };

fn tag(a: Act, i: usize) i64 {
    return @backingInt(a) * 10_000 + @as(i64, @intCast(i));
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const ui = uiOf(self) orelse return;
    const w = winOf(ui) orelse return;
    const p = pointOf(self, ev);
    const h = hitAt(w, ui, p);
    const clicks = u.obj(ev).getProperty(i64, "clickCount");
    switch (h) {
        .none => {},
        .sec_name => |id| if (clicks >= 2) beginRename(w, id),
        .sec_add => |id| addMenu(w, ui, id, 0, p),
        .sec_menu => |id| sectionMenu(w, ui, id, p),
        .tile_menu => |id| tileMenu(w, ui, id, p),
        .tile_head => |id| {
            focusTile(w, ui, id);
            if (clicks >= 2) return stepDensityOf(w, ui.tab, id, null);
            ui.drag = .{ .pane = id, .from = p };
        },
        .slot_add => |id| addMenu(w, ui, 0, id, p),
        .slot_close => |id| commands.closePaneUser(w, id),
        .slot_body => |id| focusTile(w, ui, id),
    }
}

fn focusTile(w: *Win, ui: *Ui, pane: ws.Id) void {
    w.model.setActivePane(ui.tab, pane);
    window.changed(w);
}

// Menus

fn menuAt(w: *Win, ui: *Ui, p: u.Point, items: []const overlay.Item) void {
    overlay.showMenu(w.ns, ui.view, p, items, ui, menuPicked);
}

/// + on a section or on a slot: a new terminal, a file, or a tab of this window.
fn addMenu(w: *Win, ui: *Ui, section: ws.Id, pane: ws.Id, p: u.Point) void {
    ui.menu_sec = section;
    ui.target_section = section;
    ui.target_pane = pane;
    ui.menu_tabs.clearRetainingCapacity();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var items: std.ArrayList(overlay.Item) = .empty;
    items.append(a, .{ .title = "New Terminal", .tag = tag(.new_terminal, 0) }) catch return;
    items.append(a, .{ .title = "Open File…", .tag = tag(.open_file, 0) }) catch return;
    var rows: std.ArrayList(ws.Row) = .empty;
    w.model.rows(&rows) catch {};
    defer rows.deinit(gpa);
    var first = true;
    for (rows.items) |r| {
        if (r != .tab or r.tab == ui.tab) continue;
        const t = w.model.tab(r.tab) orelse continue;
        if (t.isBoard()) continue;
        if (first) items.append(a, .{ .rule = true }) catch return;
        first = false;
        ui.menu_tabs.append(gpa, r.tab) catch return;
        const label = std.fmt.allocPrint(a, "{s}", .{w.model.displayTitle(r.tab)}) catch return;
        items.append(a, .{ .title = label, .tag = tag(.attach, ui.menu_tabs.items.len - 1) }) catch return;
    }
    menuAt(w, ui, p, items.items);
}

fn sectionMenu(w: *Win, ui: *Ui, id: ws.Id, p: u.Point) void {
    ui.menu_sec = id;
    ui.target_section = id;
    const t = w.model.tab(ui.tab) orelse return;
    const cur: u8 = if (t.panes.findSection(id)) |s| s.swatch else 0;
    const names = [_][]const u8{ "None", "Blue 1", "Blue 2", "Blue 3", "Blue 4", "Neutral" };
    var sw: [6]overlay.Item = undefined;
    for (&sw, 0..) |*it, i| it.* = .{ .title = names[i], .checked = cur == i, .tag = tag(.swatch, i) };
    ui.menu_sections.clearRetainingCapacity();
    var ids: std.ArrayList(ws.Id) = .empty;
    defer ids.deinit(gpa);
    t.panes.sectionIds(&ids) catch {};
    // Merge Into lists the other sections by name (Kore `BoardMenus.section`).
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var others: std.ArrayList(overlay.Item) = .empty;
    for (ids.items) |sid| {
        if (sid == id) continue;
        const sec = t.panes.findSection(sid) orelse continue;
        ui.menu_sections.append(gpa, sid) catch return;
        others.append(a, .{ .title = a.dupe(u8, sec.name) catch return, .tag = tag(.merge, ui.menu_sections.items.len - 1) }) catch return;
    }
    const items = [_]overlay.Item{
        .{ .title = "Rename…", .tag = tag(.rename, 0) },
        .{ .title = "Colour", .children = &sw },
        .{ .rule = true },
        .{ .title = "Split Right", .tag = tag(.split_right, 0) },
        .{ .title = "Split Down", .tag = tag(.split_down, 0) },
        .{ .title = "Merge Into", .enabled = others.items.len > 0, .children = others.items },
        .{ .rule = true },
        .{ .title = "Remove Section", .enabled = ids.items.len > 1, .destructive = true, .tag = tag(.remove_section, 0) },
    };
    menuAt(w, ui, p, &items);
}

fn tileMenu(w: *Win, ui: *Ui, pane: ws.Id, p: u.Point) void {
    ui.target_pane = pane;
    const t = w.model.tab(ui.tab) orelse return;
    const here = if (t.panes.sectionOf(pane)) |s| s.id else 0;
    var ids: std.ArrayList(ws.Id) = .empty;
    defer ids.deinit(gpa);
    t.panes.sectionIds(&ids) catch {};
    ui.menu_sections.clearRetainingCapacity();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var moves: std.ArrayList(overlay.Item) = .empty;
    for (ids.items) |sid| {
        if (sid == here) continue;
        const sec = t.panes.findSection(sid) orelse continue;
        ui.menu_sections.append(gpa, sid) catch return;
        moves.append(a, .{ .title = a.dupe(u8, sec.name) catch return, .tag = tag(.move_to, ui.menu_sections.items.len - 1) }) catch return;
    }
    // The density the tile draws at now is checked (Kore `BoardMenus.tile`).
    var cur: ?boardlayout.Density = null;
    if (w.board) |bui| for (bui.tiles.items) |tl| if (tl.pane == pane) {
        cur = boardlayout.densityOf(tl.rect.w, tl.rect.h);
    };
    const remove_title = std.fmt.allocPrint(a, "Remove from {s}", .{w.model.displayTitle(ui.tab)}) catch "Remove from Board";
    const items = [_]overlay.Item{
        .{ .title = "Split Right", .glyph = "rectangle.split.2x1", .key = "\u{2325}\u{2318}\\", .tag = tag(.split_right, 1) },
        .{ .title = "Split Down", .glyph = "rectangle.split.1x2", .key = "\u{21E7}\u{2325}\u{2318}\\", .tag = tag(.split_down, 1) },
        .{ .rule = true },
        .{ .title = "Chip", .checked = cur == .chip, .tag = tag(.density, 0) },
        .{ .title = "Card", .checked = cur == .card, .tag = tag(.density, 1) },
        .{ .title = "Full", .checked = cur == .full, .tag = tag(.density, 2) },
        .{ .rule = true },
        .{ .title = "Zoom", .key = "⇧⌘↩", .tag = tag(.zoom, 0) },
        .{ .title = "Move To", .enabled = moves.items.len > 0, .children = moves.items },
        .{ .title = "Move to Its Own Tab", .key = "⌥⌘T", .tag = tag(.own_tab, 0) },
        .{ .rule = true },
        .{ .title = remove_title, .destructive = true, .tag = tag(.remove_tile, 0) },
    };
    menuAt(w, ui, p, &items);
}

fn menuPicked(ctx: ?*anyopaque, t: i64) void {
    const ui: *Ui = @ptrCast(@alignCast(ctx.?));
    const w = winOf(ui) orelse return;
    const act: Act = std.enums.fromInt(Act, @divTrunc(t, 10_000)) orelse return;
    const idx: usize = @intCast(@mod(t, 10_000));
    // A density step records its own undo entry.
    if (act == .density) return stepDensityOf(w, ui.tab, ui.target_pane, switch (idx) {
        0 => .chip,
        1 => .card,
        else => .full,
    });
    w.model.stepBegin(ui.tab);
    defer w.model.stepEnd(ui.tab);
    switch (act) {
        .new_terminal => fillTarget(w, ui, .terminal, null),
        .open_file => openFileDialog(w, ui),
        .attach => if (idx < ui.menu_tabs.items.len) attach(w, ui, ui.menu_tabs.items[idx]),
        .rename => beginRename(w, ui.target_section),
        .swatch => {
            w.model.setSwatch(ui.tab, ui.target_section, @intCast(idx)) catch {};
            window.changed(w);
            redraw(w);
        },
        .split_right, .split_down => {
            const dir: ws.Dir = if (act == .split_right) .horizontal else .vertical;
            if (idx == 1) splitTile(w, ui.tab, ui.target_pane, dir) else splitSection(w, ui.tab, ui.target_section, dir);
        },
        .remove_section => {
            _ = w.model.removeSection(ui.tab, ui.target_section) catch {};
            window.changed(w);
        },
        .merge => if (idx < ui.menu_sections.items.len) {
            _ = w.model.mergeSection(ui.tab, ui.target_section, ui.menu_sections.items[idx]) catch {};
            window.changed(w);
        },
        .density => {},
        .move_to => if (idx < ui.menu_sections.items.len) moveTo(w, ui, ui.menu_sections.items[idx]),
        .zoom => toggleZoom(w, ui.target_pane),
        .own_tab => detach(w, ui.tab, ui.target_pane),
        .remove_tile => commands.closePaneUser(w, ui.target_pane),
    }
}

fn splitTile(w: *Win, tab: ws.Id, pane: ws.Id, dir: ws.Dir) void {
    _ = w.model.splitTile(tab, pane, dir) catch return;
    window.changed(w);
}

fn splitSection(w: *Win, tab: ws.Id, section: ws.Id, dir: ws.Dir) void {
    const sid = w.model.addSection(tab, section, dir, false) catch return;
    window.changed(w);
    beginRename(w, sid);
}

/// The slot a + acts on: the one clicked, else the first slot of the section, else a new tile in it.
fn targetSlot(w: *Win, ui: *Ui) ?ws.Id {
    if (ui.target_pane != 0) return ui.target_pane;
    const t = w.model.tab(ui.tab) orelse return null;
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    t.panes.leaves(&leaves) catch return null;
    var last: ?ws.Id = null;
    for (leaves.items) |pid| {
        const sec = t.panes.sectionOf(pid) orelse continue;
        if (sec.id != ui.target_section) continue;
        last = pid;
        if (t.panes.find(pid).?.kind == .slot) return pid;
    }
    const base = last orelse return null;
    return w.model.splitTile(ui.tab, base, .horizontal) catch null;
}

fn fillTarget(w: *Win, ui: *Ui, kind: panes.Kind, path: ?[]const u8) void {
    const pane = targetSlot(w, ui) orelse return;
    const cwd: ?[]const u8 = if (kind == .terminal) (if (w.model.folder) |f| f else runtime.defaultFolder()) else null;
    w.model.fillSlot(ui.tab, pane, kind, cwd, path) catch return;
    w.panel_focus = false;
    window.changed(w);
}

fn openFileDialog(w: *Win, ui: *Ui) void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{true});
    dlg.msgSend(void, "setCanChooseDirectories:", .{false});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url == null) return;
    fillTarget(w, ui, .file, u.utf8(u.obj(url).getProperty(objc.Object, "path")));
}

fn attach(w: *Win, ui: *Ui, src: ws.Id) void {
    var section = ui.target_section;
    if (section == 0) if (w.model.tab(ui.tab)) |t| if (t.panes.sectionOf(ui.target_pane)) |s| {
        section = s.id;
    };
    w.model.attachTab(src, ui.tab, section) catch |e| return u.log("attach failed: {s}", .{@errorName(e)});
    window.changed(w);
}

fn moveTo(w: *Win, ui: *Ui, section: ws.Id) void {
    // A tile moves by leaving its place and taking a slot's: the model has no direct move, so the pane
    // goes out as a tab and comes back in through attach.
    const out = (w.model.detachTile(ui.tab, ui.target_pane) catch return) orelse return;
    w.model.attachTab(out.tab, ui.tab, section) catch {};
    window.changed(w);
}

fn detach(w: *Win, tab: ws.Id, pane: ws.Id) void {
    _ = (w.model.detachTile(tab, pane) catch return) orelse return;
    if (w.board) |ui| ui.zoomed = null;
    window.changed(w);
}

fn toggleZoom(w: *Win, pane: ws.Id) void {
    const ui = w.board orelse return;
    ui.zoomed = if (ui.zoomed != null) null else pane;
    window.layout(w);
    redraw(w);
}

// Commands from keys and the menu

fn activeBoard(w: *Win) ?*ws.Tab {
    const t = w.model.tab(w.model.active) orelse return null;
    return if (t.isBoard()) t else null;
}

/// Shift+Cmd+B: a new board tab, its first section named at once.
pub fn newBoard(w: *Win) void {
    const where: @FieldType(ws.NewOpts, "where") = if (runtime.settings.new_tab_position == .after_current) .after_active else .end;
    const made = w.model.newBoard(.{ .where = where }) catch return;
    window.changed(w);
    if (w.model.tab(made.tab)) |t| {
        var ids: std.ArrayList(ws.Id) = .empty;
        defer ids.deinit(gpa);
        t.panes.sectionIds(&ids) catch return;
        if (ids.items.len > 0) beginRename(w, ids.items[0]);
    }
}

pub fn splitActive(w: *Win, dir: ws.Dir) void {
    const t = activeBoard(w) orelse return;
    w.model.stepBegin(t.id);
    defer w.model.stepEnd(t.id);
    splitTile(w, t.id, t.active_pane, dir);
}

pub fn zoomActive(w: *Win) void {
    const t = activeBoard(w) orelse return;
    toggleZoom(w, t.active_pane);
}

pub fn detachActive(w: *Win) void {
    const t = activeBoard(w) orelse return;
    detach(w, t.id, t.active_pane);
}

// Renaming a section in place

fn beginRename(w: *Win, section: ws.Id) void {
    const ui = w.board orelse return;
    if (ui.rename != null) endRename(ui, false);
    const t = w.model.tab(ui.tab) orelse return;
    const sec = t.panes.findSection(section) orelse return;
    for (ui.secs.items) |s| if (s.id == section) {
        const nr = nameRect(ui, s);
        const f = u.cls("NSTextField").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{u.Rect{ .x = nr.x, .y = nr.y + 3, .w = nr.w, .h = nr.h - 6 }});
        f.msgSend(void, "setStringValue:", .{u.strn(sec.name).value});
        f.msgSend(void, "setFont:", .{u.cls("NSFont").msgSend(objc.Object, "systemFontOfSize:", .{z(look.font.label)}).value});
        f.msgSend(void, "setTextColor:", .{draw.col(pal().text, 1).value});
        f.msgSend(void, "setBackgroundColor:", .{draw.col(pal().surface, 1).value});
        f.msgSend(void, "setDrawsBackground:", .{true});
        f.msgSend(void, "setBezeled:", .{false});
        f.msgSend(void, "setFocusRingType:", .{@as(u64, 1)});
        f.msgSend(void, "setDelegate:", .{field_delegate.?.value});
        ui.view.msgSend(void, "addSubview:", .{f.value});
        ui.rename = .{ .section = section, .field = f };
        _ = w.ns.msgSend(bool, "makeFirstResponder:", .{f.value});
        w.ns.getProperty(objc.Object, "firstResponder").msgSend(void, "selectAll:", .{@as(?*anyopaque, null)});
        return;
    };
}

fn placeField(ui: *Ui) void {
    const r = ui.rename orelse return;
    for (ui.secs.items) |s| if (s.id == r.section) {
        const nr = nameRect(ui, s);
        r.field.msgSend(void, "setFrame:", .{u.Rect{ .x = nr.x, .y = nr.y + 3, .w = nr.w, .h = nr.h - 6 }});
        return;
    };
}

fn endRename(ui: *Ui, commit: bool) void {
    const r = ui.rename orelse return;
    ui.rename = null;
    var buf: [200]u8 = undefined;
    const typed = u.utf8(r.field.msgSend(objc.Object, "stringValue", .{}));
    const n = @min(typed.len, buf.len);
    @memcpy(buf[0..n], typed[0..n]);
    r.field.msgSend(void, "setDelegate:", .{@as(?*anyopaque, null)});
    r.field.msgSend(void, "removeFromSuperview", .{});
    const w = winOf(ui) orelse return;
    if (commit) {
        const name = std.mem.trim(u8, buf[0..n], " \t");
        if (name.len > 0) w.model.renameSection(ui.tab, r.section, name) catch {};
    }
    window.changed(w);
    window.focusActive(w);
}

fn fieldOwner(control: u.Id) ?*Ui {
    const sv = u.obj(control).getProperty(u.Id, "superview");
    if (sv == null) return null;
    return uiOf(sv);
}

fn fieldCommand(_: u.Id, _: u.Sel, control: u.Id, _: u.Id, sel: u.Sel) callconv(.c) bool {
    const ui = fieldOwner(control) orelse return false;
    const name = std.mem.span(objc.c.sel_getName(sel));
    if (std.mem.eql(u8, name, "insertNewline:")) {
        endRename(ui, true);
        return true;
    }
    if (std.mem.eql(u8, name, "cancelOperation:")) {
        endRename(ui, false);
        return true;
    }
    return false;
}

fn fieldEnded(_: u.Id, _: u.Sel, note: u.Id) callconv(.c) void {
    const obj = u.obj(note).getProperty(u.Id, "object");
    if (obj == null) return;
    if (fieldOwner(obj)) |ui| if (ui.rename != null) endRename(ui, true);
}
