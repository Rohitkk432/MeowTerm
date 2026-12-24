//! Pure layout and hit testing for the in-window overlay kit (ui/overlay.zig): tooltip, context
//! menu, confirm dialog, popover and modal. No AppKit here, so every rule has a unit test.
//! Sizes come from look.zig and follow the zoom.
const std = @import("std");
const look = @import("look.zig");

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };
pub const Point = struct { x: f64, y: f64 };

pub fn contains(r: Rect, p: Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

/// A context menu: rows of 28 at 100 percent zoom, a second small line makes a row 42, and a list longer than 480 scrolls.
pub fn menuPad() f64 {
    return look.z(look.menu.pad);
}
fn ruleH() f64 {
    return look.stroke.hairline + 2 * look.z(look.menu.rule_gap);
}
/// The edge keeps this much window around a menu or popover (`Space.sm`).
pub const edge: f64 = look.space.sm;
pub const tip_gap: f64 = look.tooltip.gap;
pub const tip_pad_x: f64 = look.tooltip.pad_x;
pub const tip_pad_y: f64 = look.tooltip.pad_y;
pub const tip_max_w: f64 = look.tooltip.max_w;
pub fn confirmPad() f64 {
    return look.z(look.dialog.pad);
}
pub fn buttonH() f64 {
    return look.z(look.dialog.button_h);
}
pub const popover_gap: f64 = 4;

pub const MenuItem = struct {
    title: []const u8 = "",
    rule: bool = false,
    /// A small heading over the rows that follow; it cannot be picked.
    header: bool = false,
    enabled: bool = true,
    /// The row has a second line.
    note: bool = false,
};

pub fn isActionable(it: MenuItem) bool {
    return !it.rule and !it.header and it.enabled;
}

pub fn menuItemH(it: MenuItem) f64 {
    if (it.rule) return ruleH();
    return look.z(if (it.header) look.menu.header_h else if (it.note) look.menu.note_row_h else look.menu.row_h);
}

/// Content height of a menu list: rows, rules and the padding.
pub fn menuHeight(items: []const MenuItem) f64 {
    var h: f64 = 2 * menuPad();
    for (items) |it| h += menuItemH(it);
    return h;
}

/// The height a menu takes on screen; a longer list scrolls.
pub fn menuViewH(items: []const MenuItem) f64 {
    return @min(look.z(look.menu.max_h), menuHeight(items));
}

/// Top of item `i` inside the list (before scrolling).
pub fn menuItemTop(items: []const MenuItem, i: usize) f64 {
    var y: f64 = menuPad();
    for (items[0..i]) |it| y += menuItemH(it);
    return y;
}

/// The row that can be picked at `y` (measured from the menu's top, after adding the scroll offset).
pub fn menuHit(items: []const MenuItem, y: f64) ?usize {
    var top: f64 = menuPad();
    for (items, 0..) |it, i| {
        const h = menuItemH(it);
        if (y >= top and y < top + h) return if (isActionable(it)) i else null;
        top += h;
    }
    return null;
}

/// The scroll offset that shows item `i` whole in a menu `view_h` tall, moving as little as possible from `scroll`.
pub fn menuReveal(items: []const MenuItem, i: usize, scroll: f64, view_h: f64) f64 {
    const top = menuItemTop(items, i);
    const bottom = top + menuItemH(items[i]);
    if (top - menuPad() < scroll) return top - menuPad();
    if (bottom + menuPad() > scroll + view_h) return bottom + menuPad() - view_h;
    return scroll;
}

/// Where the menu of a control goes: under it with a gap of 4, or over it when there is no room below, so it never covers the
/// control. The left edges match, or the right ones. When neither side has room for the whole list it takes the larger side
/// and scrolls.
pub fn menuBelow(anchor: Rect, w: f64, h: f64, right: bool, bounds: Rect) Rect {
    const below = bounds.y + bounds.h - edge - (anchor.y + anchor.h + popover_gap);
    const above = anchor.y - popover_gap - (bounds.y + edge);
    const x = std.math.clamp(if (right) anchor.x + anchor.w - w else anchor.x, bounds.x + edge, @max(bounds.x + edge, bounds.x + bounds.w - edge - w));
    if (h <= below or below >= above) return .{ .x = x, .y = anchor.y + anchor.h + popover_gap, .w = w, .h = @max(0, @min(h, below)) };
    const uh = @min(h, above);
    return .{ .x = x, .y = anchor.y - popover_gap - uh, .w = w, .h = uh };
}

/// Where a submenu goes: beside its parent, 4 away, its first row level with the parent's row at `row_y`. It moves to the left
/// side when the window ends at the right.
pub fn submenuRect(parent: Rect, row_y: f64, w: f64, h: f64, bounds: Rect) Rect {
    const right = parent.x + parent.w + popover_gap;
    const left = parent.x - popover_gap - w;
    const x = if (right + w <= bounds.x + bounds.w - edge or left < bounds.x + edge) right else left;
    return fit(.{ .x = x, .y = row_y - menuPad() }, w, h, bounds);
}

/// Whether a pointer that went from `prev` to `now` is on its way to the open submenu `sub`: `now` lies in the triangle between
/// `prev` and the submenu's near edge. While it does, the rows it crosses do not take the selection, so a diagonal path into the
/// submenu keeps it open.
pub fn towardSubmenu(prev: Point, now: Point, sub: Rect) bool {
    const near = if (sub.x >= prev.x) sub.x else sub.x + sub.w;
    if (near == prev.x) return false;
    const t = (now.x - prev.x) / (near - prev.x);
    if (t <= 0 or t > 1) return false;
    const slack = 2;
    const top = prev.y + (sub.y - prev.y) * t - slack;
    const bottom = prev.y + (sub.y + sub.h - prev.y) * t + slack;
    return now.y >= top and now.y <= bottom;
}

/// Next actionable index from `cur` in direction `dir` (1 or -1), wrapping; null when none.
pub fn menuNext(items: []const MenuItem, cur: ?usize, dir: i32) ?usize {
    var n: usize = 0;
    for (items) |it| {
        if (isActionable(it)) n += 1;
    }
    if (n == 0) return null;
    var i: i64 = if (cur) |c| @intCast(c) else if (dir > 0) -1 else @as(i64, @intCast(items.len));
    var guard: usize = 0;
    while (guard <= items.len) : (guard += 1) {
        i += dir;
        if (i < 0) i = @intCast(items.len - 1);
        if (i >= items.len) i = 0;
        if (isActionable(items[@intCast(i)])) return @intCast(i);
    }
    return null;
}

/// The next actionable item after `cur` whose title starts with `ch` (case-insensitive), wrapping: typing a letter again goes on
/// to the next match.
pub fn menuTypeSelect(items: []const MenuItem, cur: ?usize, ch: u8) ?usize {
    const from = if (cur) |c| c + 1 else 0;
    for (0..items.len) |k| {
        const i = (from + k) % items.len;
        const it = items[i];
        if (isActionable(it) and it.title.len > 0 and std.ascii.toLower(it.title[0]) == std.ascii.toLower(ch)) return i;
    }
    return null;
}

/// the reference design `OptionsMenu.fitting`: the point is the top left; the box stays `edge` inside the window.
pub fn fit(point: Point, w: f64, h: f64, bounds: Rect) Rect {
    const room = Rect{ .x = bounds.x + edge, .y = bounds.y + edge, .w = @max(0, bounds.w - 2 * edge), .h = @max(0, bounds.h - 2 * edge) };
    const fw = @min(w, room.w);
    const fh = @min(h, room.h);
    return .{
        .x = std.math.clamp(point.x, room.x, @max(room.x, room.x + room.w - fw)),
        .y = std.math.clamp(point.y, room.y, @max(room.y, room.y + room.h - fh)),
        .w = fw,
        .h = fh,
    };
}

/// A tooltip below the pointer, flipped above when it would leave the window.
pub fn tooltipRect(pointer: Point, text_w: f64, text_h: f64, bounds: Rect) Rect {
    const w = @min(text_w + 2 * tip_pad_x, tip_max_w + 2 * tip_pad_x);
    const h = text_h + 2 * tip_pad_y;
    var y = pointer.y + tip_gap;
    if (y + h > bounds.y + bounds.h - edge) y = pointer.y - tip_gap - h;
    const x = std.math.clamp(pointer.x, bounds.x + edge, @max(bounds.x + edge, bounds.x + bounds.w - edge - w));
    return .{ .x = x, .y = @max(bounds.y + edge, y), .w = w, .h = h };
}

/// A popover under `anchor`, right edges aligned when `align_right`; above when there is no room below.
pub fn popoverRect(anchor: Rect, w: f64, h: f64, bounds: Rect, align_right: bool) Rect {
    var y = anchor.y + anchor.h + popover_gap;
    if (y + h > bounds.y + bounds.h - edge and anchor.y - popover_gap - h >= bounds.y + edge) y = anchor.y - popover_gap - h;
    const x = if (align_right) anchor.x + anchor.w - w else anchor.x;
    return fit(.{ .x = x, .y = y }, w, h, bounds);
}

/// A card of `w` x `h`, centred in the window and no larger than it.
pub fn centered(w: f64, h: f64, bounds: Rect) Rect {
    const cw = @min(w, bounds.w - 2 * edge);
    const ch = @min(h, bounds.h - 2 * edge);
    return .{ .x = bounds.x + (bounds.w - cw) / 2, .y = bounds.y + (bounds.h - ch) / 2, .w = cw, .h = ch };
}

pub const max_buttons = 4;

pub const ButtonLayout = struct {
    rects: [max_buttons]Rect = undefined,
    n: usize = 0,
};

/// The width a row of buttons needs.
pub fn buttonsW(widths: []const f64) f64 {
    if (widths.len == 0) return 0;
    const l = buttonRow(.{ .x = 0, .y = 0, .w = 0, .h = 0 }, 0, widths);
    const end = l.rects[widths.len - 1];
    return end.x + end.w - l.rects[0].x;
}

/// Dialog buttons in one row at `y`, all at the trailing edge in the given order (the default last).
/// `widths` are the text widths; a button is its text plus `button_pad` on both sides, never under
/// `button_min_w`. All of it follows the zoom.
pub fn buttonRow(card: Rect, y: f64, widths: []const f64) ButtonLayout {
    var out = ButtonLayout{};
    const n = @min(widths.len, max_buttons);
    out.n = n;
    var right = card.x + card.w - confirmPad();
    var i = n;
    while (i > 0) {
        i -= 1;
        const w = @max(widths[i] + 2 * look.z(look.dialog.button_pad), look.z(look.dialog.button_min_w));
        right -= w;
        out.rects[i] = .{ .x = right, .y = y, .w = w, .h = buttonH() };
        right -= look.z(look.dialog.button_gap);
    }
    return out;
}

pub fn buttonAt(l: ButtonLayout, p: Point) ?usize {
    for (l.rects[0..l.n], 0..) |r, i| if (contains(r, p)) return i;
    return null;
}

test "menu height counts rows, rules, headings and rows with a note, and a long list is capped" {
    const items = [_]MenuItem{ .{ .title = "In this folder", .header = true }, .{ .title = "Open" }, .{ .rule = true }, .{ .title = "Rename", .note = true } };
    try std.testing.expectEqual(@as(f64, 10 + 22 + 28 + 11 + 42), menuHeight(&items));
    try std.testing.expectEqual(@as(f64, 5 + 22 + 28 + 11), menuItemTop(&items, 3));
    var many: [40]MenuItem = undefined;
    for (&many) |*m| m.* = .{ .title = "x" };
    try std.testing.expectEqual(look.menu.max_h, menuViewH(&many));
}

test "menu hit testing skips headings, rules and disabled rows" {
    const items = [_]MenuItem{ .{ .title = "A" }, .{ .rule = true }, .{ .title = "B", .enabled = false }, .{ .title = "C", .note = true }, .{ .title = "D", .header = true } };
    try std.testing.expectEqual(@as(?usize, null), menuHit(&items, 2));
    try std.testing.expectEqual(@as(?usize, 0), menuHit(&items, 10));
    try std.testing.expectEqual(@as(?usize, null), menuHit(&items, 5 + 28 + 4));
    try std.testing.expectEqual(@as(?usize, null), menuHit(&items, 5 + 28 + 11 + 10));
    try std.testing.expectEqual(@as(?usize, 3), menuHit(&items, 5 + 28 + 11 + 28 + 40));
    try std.testing.expectEqual(@as(?usize, null), menuHit(&items, 5 + 28 + 11 + 28 + 42 + 5));
    try std.testing.expectEqual(@as(?usize, null), menuHit(&items, 500));
}

test "menu keyboard moves over actionable rows and wraps" {
    const items = [_]MenuItem{ .{ .title = "A" }, .{ .rule = true }, .{ .title = "B", .enabled = false }, .{ .title = "C" }, .{ .title = "Cut" } };
    try std.testing.expectEqual(@as(?usize, 0), menuNext(&items, null, 1));
    try std.testing.expectEqual(@as(?usize, 4), menuNext(&items, null, -1));
    try std.testing.expectEqual(@as(?usize, 3), menuNext(&items, 0, 1));
    try std.testing.expectEqual(@as(?usize, 0), menuNext(&items, 4, 1));
    try std.testing.expectEqual(@as(?usize, 4), menuNext(&items, 0, -1));
    const none = [_]MenuItem{ .{ .rule = true }, .{ .title = "x", .header = true } };
    try std.testing.expectEqual(@as(?usize, null), menuNext(&none, null, 1));
    // The same letter again goes to the next match, then back to the first.
    try std.testing.expectEqual(@as(?usize, 3), menuTypeSelect(&items, null, 'c'));
    try std.testing.expectEqual(@as(?usize, 4), menuTypeSelect(&items, 3, 'c'));
    try std.testing.expectEqual(@as(?usize, 3), menuTypeSelect(&items, 4, 'C'));
    try std.testing.expectEqual(@as(?usize, null), menuTypeSelect(&items, null, 'b'));
}

test "the keyboard scrolls a long menu only as far as the row needs" {
    var many: [40]MenuItem = undefined;
    for (&many) |*m| m.* = .{ .title = "x" };
    try std.testing.expectEqual(@as(f64, 0), menuReveal(&many, 2, 0, 200));
    try std.testing.expectEqual(@as(f64, 5 + 10 * 28 + 5 - 200), menuReveal(&many, 9, 0, 200));
    try std.testing.expectEqual(@as(f64, 28), menuReveal(&many, 1, 90, 200));
}

test "a control's menu opens 4 under it with matching edges, and over it when there is no room below" {
    const b = Rect{ .x = 0, .y = 0, .w = 900, .h = 700 };
    const btn = Rect{ .x = 700, .y = 10, .w = 30, .h = 30 };
    const l = menuBelow(btn, 160, 300, false, b);
    try std.testing.expectEqual(@as(f64, 44), l.y);
    try std.testing.expectEqual(btn.x, l.x);
    const r = menuBelow(btn, 160, 300, true, b);
    try std.testing.expectEqual(btn.x + btn.w, r.x + r.w);
    const low = menuBelow(.{ .x = 100, .y = 650, .w = 80, .h = 28 }, 248, 200, false, b);
    try std.testing.expectEqual(@as(f64, 650 - 4), low.y + low.h);
    // Too tall for both sides: it takes the larger one and stays clear of the control.
    const mid = Rect{ .x = 100, .y = 300, .w = 80, .h = 28 };
    const tall = menuBelow(mid, 248, 900, false, b);
    try std.testing.expect(tall.y == mid.y + mid.h + 4 and tall.y + tall.h <= 700 - edge);
}

test "a submenu opens beside its row and moves to the left at the window's edge" {
    const b = Rect{ .x = 0, .y = 0, .w = 900, .h = 700 };
    const parent = Rect{ .x = 100, .y = 100, .w = 248, .h = 300 };
    const r = submenuRect(parent, 180, 180, 120, b);
    try std.testing.expectEqual(@as(f64, 100 + 248 + 4), r.x);
    try std.testing.expectEqual(@as(f64, 180 - 5), r.y);
    const e = submenuRect(.{ .x = 640, .y = 100, .w = 248, .h = 300 }, 180, 180, 120, b);
    try std.testing.expectEqual(@as(f64, 640 - 4 - 180), e.x);
    // At the bottom it moves up instead of leaving the window.
    try std.testing.expect(submenuRect(parent, 680, 180, 120, b).y + 120 <= 700 - edge);
}

test "the dead zone lets the pointer travel diagonally into the submenu, on both sides" {
    const sub = Rect{ .x = 350, .y = 100, .w = 180, .h = 200 };
    try std.testing.expect(towardSubmenu(.{ .x = 200, .y = 120 }, .{ .x = 230, .y = 140 }, sub));
    // Straight down to the next row, or away from the submenu, is not on the way.
    try std.testing.expect(!towardSubmenu(.{ .x = 200, .y = 120 }, .{ .x = 200, .y = 150 }, sub));
    try std.testing.expect(!towardSubmenu(.{ .x = 200, .y = 120 }, .{ .x = 180, .y = 125 }, sub));
    try std.testing.expect(!towardSubmenu(.{ .x = 200, .y = 120 }, .{ .x = 210, .y = 160 }, sub));
    const left = Rect{ .x = 10, .y = 100, .w = 180, .h = 200 };
    try std.testing.expect(towardSubmenu(.{ .x = 300, .y = 120 }, .{ .x = 270, .y = 140 }, left));
    try std.testing.expect(!towardSubmenu(.{ .x = 300, .y = 120 }, .{ .x = 320, .y = 130 }, left));
}

test "fit keeps a menu 6 points inside the window" {
    const b = Rect{ .x = 0, .y = 0, .w = 800, .h = 600 };
    const r = fit(.{ .x = 790, .y = 590 }, 280, 100, b);
    try std.testing.expectEqual(@as(f64, 800 - 6 - 280), r.x);
    try std.testing.expectEqual(@as(f64, 600 - 6 - 100), r.y);
    const s = fit(.{ .x = -10, .y = -10 }, 280, 100, b);
    try std.testing.expectEqual(@as(f64, 6), s.x);
    try std.testing.expectEqual(@as(f64, 6), s.y);
    const tiny = fit(.{ .x = 0, .y = 0 }, 280, 100, .{ .x = 0, .y = 0, .w = 100, .h = 60 });
    try std.testing.expectEqual(@as(f64, 88), tiny.w);
    try std.testing.expectEqual(@as(f64, 48), tiny.h);
}

test "tooltip sits below the pointer and flips above at the bottom edge" {
    const b = Rect{ .x = 0, .y = 0, .w = 800, .h = 600 };
    const below = tooltipRect(.{ .x = 100, .y = 100 }, 60, 14, b);
    try std.testing.expectEqual(@as(f64, 114), below.y);
    const above = tooltipRect(.{ .x = 100, .y = 590 }, 60, 14, b);
    try std.testing.expect(above.y + above.h < 590);
    const right = tooltipRect(.{ .x = 795, .y = 100 }, 60, 14, b);
    try std.testing.expect(right.x + right.w <= 800 - edge + 0.001);
    const wide = tooltipRect(.{ .x = 0, .y = 0 }, 5000, 14, b);
    try std.testing.expectEqual(tip_max_w + 2 * tip_pad_x, wide.w);
}

test "popover hangs under its anchor, flips above, and aligns right" {
    const b = Rect{ .x = 0, .y = 0, .w = 900, .h = 700 };
    const anchor = Rect{ .x = 800, .y = 4, .w = 28, .h = 28 };
    const p = popoverRect(anchor, 380, 300, b, true);
    try std.testing.expectEqual(@as(f64, 800 + 28 - 380), p.x);
    try std.testing.expectEqual(@as(f64, 36), p.y);
    const low = popoverRect(.{ .x = 100, .y = 650, .w = 28, .h = 28 }, 250, 200, b, false);
    try std.testing.expectEqual(@as(f64, 650 - 4 - 200), low.y);
}

test "the card can be made wide enough for its buttons" {
    const widths = [_]f64{ 60, 150, 90 };
    const w = buttonsW(&widths) + 2 * look.dialog.pad;
    const l = buttonRow(.{ .x = 0, .y = 0, .w = w, .h = 100 }, 50, &widths);
    try std.testing.expectApproxEqAbs(look.dialog.pad, l.rects[0].x, 0.01);
    try std.testing.expectEqual(@as(f64, 0), buttonsW(&.{}));
}

test "dialog buttons: all trailing in order, minimum width, hit testing" {
    const card = centered(look.dialog.list_width, 200, .{ .x = 0, .y = 0, .w = 900, .h = 700 });
    const l = buttonRow(card, card.y + 150, &.{ 20, 100, 60 });
    try std.testing.expectEqual(@as(usize, 3), l.n);
    try std.testing.expectEqual(card.x + card.w - confirmPad(), l.rects[2].x + l.rects[2].w);
    try std.testing.expectEqual(l.rects[1].x + l.rects[1].w + look.dialog.button_gap, l.rects[2].x);
    try std.testing.expect(l.rects[0].x > card.x + card.w / 2 - 200);
    try std.testing.expect(l.rects[0].x + l.rects[0].w < l.rects[1].x);
    try std.testing.expectEqual(look.dialog.button_min_w, l.rects[0].w);
    const one = buttonRow(card, 0, &.{12});
    try std.testing.expectEqual(card.x + card.w - confirmPad(), one.rects[0].x + one.rects[0].w);
    const mid = Point{ .x = l.rects[1].x + 2, .y = l.rects[1].y + 2 };
    try std.testing.expectEqual(@as(?usize, 1), buttonAt(l, mid));
    try std.testing.expectEqual(@as(?usize, null), buttonAt(l, .{ .x = 0, .y = 0 }));
}
