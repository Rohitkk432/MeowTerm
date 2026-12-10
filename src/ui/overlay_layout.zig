//! Pure layout and hit testing for the in-window overlay kit (ui/overlay.zig): tooltip, context
//! menu, confirm dialog, popover and modal. No AppKit here, so every rule has a unit test.
//! Numbers follow the reference design: menus are 280 wide with 28 point rows (OptionsMenu.swift `Layout.Options`),
//! 4 point padding, at most 260 high; the delete card is 520 wide; the modal keeps 12 points
//! around it (HistoryModal.swift); the history panel is `min(380, window - 16)`.
const std = @import("std");
const look = @import("look.zig");

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };
pub const Point = struct { x: f64, y: f64 };

pub fn contains(r: Rect, p: Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

/// the reference design `Layout.Options`.
pub const menu_w: f64 = 280;
pub const menu_row: f64 = 28;
pub const menu_max: f64 = 260;
pub const menu_pad: f64 = look.space.xs;
/// A rule between entries: 1 point with 4 above and below.
pub const rule_h: f64 = look.stroke.hairline + 2 * look.space.xs;
/// The edge keeps this much window around a menu or popover (`Space.sm`).
pub const edge: f64 = look.space.sm;
pub const tip_gap: f64 = look.tooltip.gap;
pub const tip_pad_x: f64 = look.tooltip.pad_x;
pub const tip_pad_y: f64 = look.tooltip.pad_y;
pub const tip_max_w: f64 = look.tooltip.max_w;
pub const confirm_w: f64 = 520;
pub const confirm_pad: f64 = look.dialog.pad;
pub const button_h: f64 = look.dialog.button_h;
pub const button_pad: f64 = look.dialog.button_pad;
pub const modal_margin: f64 = look.space.xl;
pub const popover_gap: f64 = 4;

// Corner marks (M8, the reference design `CornerMarks.swift`): four heavier arcs at a panel's corners. Each arm runs
// up to 20 points from the outer corner, or 30 percent of the shorter side, never less than the
// arc plus 2 points of straight edge, and follows the panel's radius with its outer edge on the
// panel's own. Shown, the arms grow out of the middle of each arc.

pub const mark_width: f64 = look.stroke.corner_mark;
pub const mark_max_arm: f64 = 20;
pub const mark_share: f64 = 0.3;
pub const mark_min_straight: f64 = 2;
/// the reference design `Motion.drawIn`: 0.18 s.
pub const mark_ms: i64 = 180;

pub const Corner = enum { top_leading, top_trailing, bottom_leading, bottom_trailing };

/// The arm's length for a panel `w` by `h` with corner radius `radius`.
pub fn markArm(w: f64, h: f64, radius: f64) f64 {
    const bw = w - mark_width;
    const bh = h - mark_width;
    const short = @min(bw, bh);
    const r = @max(radius - mark_width / 2, 0);
    return @max(0, @min(@min(@max(short * mark_share, r + mark_min_straight), mark_max_arm), short / 2));
}

pub const max_mark_points = 24;

/// The points of one corner's arm, grown to `progress` (0 to 1) from the middle of its arc.
/// Returns how many of `out` are set; a polyline, the arc cut into 8 pieces.
pub fn cornerMark(corner: Corner, w: f64, h: f64, radius: f64, progress: f64, out: *[max_mark_points]Point) usize {
    const half = mark_width / 2;
    const left = half;
    const top = half;
    const right = w - half;
    const bottom = h - half;
    const arm = markArm(w, h, radius);
    const r = @max(radius - half, 0);
    const rr = @min(r, arm);
    const hs: f64 = switch (corner) {
        .top_leading, .bottom_leading => 1,
        else => -1,
    };
    const vs: f64 = switch (corner) {
        .top_leading, .top_trailing => 1,
        else => -1,
    };
    const cx: f64 = if (hs > 0) left else right;
    const cy: f64 = if (vs > 0) top else bottom;
    var pts: [12]Point = undefined;
    var n: usize = 0;
    pts[n] = .{ .x = cx, .y = cy + vs * arm };
    n += 1;
    pts[n] = .{ .x = cx, .y = cy + vs * rr };
    n += 1;
    const centre = Point{ .x = cx + hs * rr, .y = cy + vs * rr };
    var k: usize = 1;
    while (k <= 8) : (k += 1) {
        const th = std.math.pi / 2.0 * @as(f64, @floatFromInt(k)) / 8.0;
        pts[n] = .{ .x = centre.x - hs * rr * @cos(th), .y = centre.y - vs * rr * @sin(th) };
        n += 1;
    }
    pts[n] = .{ .x = cx + hs * arm, .y = cy };
    n += 1;
    // Cumulative length along the polyline, then cut it to the middle `progress` of its length.
    var cum: [12]f64 = undefined;
    cum[0] = 0;
    for (1..n) |i| cum[i] = cum[i - 1] + std.math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y);
    const total = cum[n - 1];
    const p = std.math.clamp(progress, 0, 1);
    if (p <= 0 or total <= 0) return 0;
    const t0 = (1 - p) / 2 * total;
    const t1 = (1 + p) / 2 * total;
    var m: usize = 0;
    out[m] = pointAt(&pts, &cum, n, t0);
    m += 1;
    for (1..n - 1) |i| if (cum[i] > t0 and cum[i] < t1) {
        out[m] = pts[i];
        m += 1;
    };
    out[m] = pointAt(&pts, &cum, n, t1);
    m += 1;
    return m;
}

fn pointAt(pts: []const Point, cum: []const f64, n: usize, t: f64) Point {
    var i: usize = 1;
    while (i < n - 1 and cum[i] < t) i += 1;
    const seg = cum[i] - cum[i - 1];
    const f = if (seg > 0) (t - cum[i - 1]) / seg else 0;
    return .{ .x = pts[i - 1].x + (pts[i].x - pts[i - 1].x) * f, .y = pts[i - 1].y + (pts[i].y - pts[i - 1].y) * f };
}

pub fn markProgress(elapsed_ms: i64, reduce_motion: bool) f64 {
    if (reduce_motion) return 1;
    const t = @as(f64, @floatFromInt(@max(0, elapsed_ms))) / @as(f64, @floatFromInt(mark_ms));
    const x = 1 - std.math.clamp(t, 0, 1);
    return 1 - x * x * x;
}

pub const MenuItem = struct {
    title: []const u8 = "",
    rule: bool = false,
    enabled: bool = true,
    checked: bool = false,
    destructive: bool = false,
    has_children: bool = false,
    key: []const u8 = "",
};

pub fn isActionable(it: MenuItem) bool {
    return !it.rule and it.enabled;
}

/// Content height of a menu list: rows, rules and the 4 point padding; a submenu adds a Back row.
pub fn menuHeight(items: []const MenuItem, back_row: bool) f64 {
    var h: f64 = 2 * menu_pad;
    if (back_row) h += menu_row;
    for (items) |it| h += if (it.rule) rule_h else menu_row;
    return h;
}

/// The size a menu takes: capped at 260, then it scrolls.
pub fn menuSize(items: []const MenuItem, back_row: bool) struct { w: f64, h: f64 } {
    return .{ .w = menu_w, .h = @min(menu_max, menuHeight(items, back_row)) };
}

/// Top of item `i` inside the list (before scrolling).
pub fn menuItemTop(items: []const MenuItem, back_row: bool, i: usize) f64 {
    var y: f64 = menu_pad;
    if (back_row) y += menu_row;
    for (items[0..i]) |it| y += if (it.rule) rule_h else menu_row;
    return y;
}

pub const MenuHit = union(enum) { none, back, item: usize };

/// What lies at `y` (measured from the menu's top, after adding the scroll offset).
pub fn menuHit(items: []const MenuItem, back_row: bool, y: f64) MenuHit {
    var top: f64 = menu_pad;
    if (back_row) {
        if (y >= top and y < top + menu_row) return .back;
        top += menu_row;
    }
    for (items, 0..) |it, i| {
        const h: f64 = if (it.rule) rule_h else menu_row;
        if (y >= top and y < top + h) return if (isActionable(it)) .{ .item = i } else .none;
        top += h;
    }
    return .none;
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

/// First actionable item whose title starts with `ch` (case-insensitive): The reference design's type to select.
pub fn menuTypeSelect(items: []const MenuItem, ch: u8) ?usize {
    for (items, 0..) |it, i| {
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

/// The history panel: `min(380, max(window - 16, 200))` wide (Layout.Window).
/// P1: the History card under its button.
pub const history_dropdown_w: f64 = 340;

/// P1: the dropdown's rectangle in a window of `win_w` x `win_h`: its right edge is the History button's (`edge`), it
/// stays 8 points inside the window, and it is at most 520 tall and never below the bottom margin.
pub fn dropdownRect(win_w: f64, win_h: f64, top: f64, button_right: f64, lines: usize) Rect {
    const hl = @import("history_layout.zig");
    const cw = @min(history_dropdown_w, @max(win_w - 16, 200));
    const maxh = @max(0, @min(520, win_h - top - hl.panel_bottom_margin));
    return .{ .x = std.math.clamp(button_right - cw, 8, @max(8, win_w - cw - 8)), .y = top, .w = cw, .h = hl.panelHeight(lines, maxh) };
}

/// H2: the wide History popover. Its right edge is the History button's (`button_right`); it stays 8 points inside the
/// window, is at most 520 tall, and with a detail pane at least `pane_min_h` tall when the window has the room.
pub fn wideHistoryRect(win_w: f64, win_h: f64, top: f64, button_right: f64, lines: usize, extra_top: f64, extra_empty: f64) Rect {
    const hl = @import("history_layout.zig");
    const cw = hl.popWidth(win_w);
    const room = win_h - top - hl.panel_bottom_margin;
    const maxh = @max(0, @min(520, room));
    var h = hl.panelHeightEx(lines, maxh, extra_top, extra_empty);
    if (hl.popHasPane(cw)) h = @max(h, @min(hl.pane_min_h, maxh));
    return .{ .x = std.math.clamp(button_right - cw, 8, @max(8, win_w - cw - 8)), .y = top, .w = cw, .h = h };
}

pub fn historyPanelWidth(window_w: f64) f64 {
    return @min(380, @max(window_w - 16, 200));
}

/// The modal fills the window less 12 points each side, never under 560 x 400 unless the window is smaller.
pub fn modalRect(bounds: Rect) Rect {
    const w = @max(bounds.w - 2 * modal_margin, @min(560, bounds.w));
    const h = @max(bounds.h - 2 * modal_margin, @min(400, bounds.h));
    return .{ .x = bounds.x + (bounds.w - w) / 2, .y = bounds.y + (bounds.h - h) / 2, .w = w, .h = h };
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

/// Dialog buttons in one row at `y`, all at the trailing edge in the given order (the default last).
/// `widths` are the text widths; a button is its text plus `button_pad` on both sides, never under
/// `button_min_w`.
pub fn buttonRow(card: Rect, y: f64, widths: []const f64) ButtonLayout {
    var out = ButtonLayout{};
    const n = @min(widths.len, max_buttons);
    out.n = n;
    var right = card.x + card.w - confirm_pad;
    var i = n;
    while (i > 0) {
        i -= 1;
        const w = @max(widths[i] + 2 * button_pad, look.dialog.button_min_w);
        right -= w;
        out.rects[i] = .{ .x = right, .y = y, .w = w, .h = button_h };
        right -= look.dialog.button_gap;
    }
    return out;
}

pub fn buttonAt(l: ButtonLayout, p: Point) ?usize {
    for (l.rects[0..l.n], 0..) |r, i| if (contains(r, p)) return i;
    return null;
}

/// Height of a dialog card: padding, title, body lines (16 each), optional list and field, buttons.
pub fn confirmHeight(body_lines: usize, list_h: f64, input: bool) f64 {
    var h: f64 = 2 * confirm_pad + look.dialog.title_h;
    if (body_lines > 0) h += look.dialog.title_gap + @as(f64, @floatFromInt(body_lines)) * look.z(look.dialog.line_h);
    if (list_h > 0) h += look.dialog.gap + list_h;
    if (input) h += look.dialog.gap + look.dialog.field_h;
    h += look.dialog.buttons_gap + button_h;
    return h;
}

test "menu height counts rows and rules and caps at 260" {
    const items = [_]MenuItem{ .{ .title = "Open" }, .{ .rule = true }, .{ .title = "Rename" } };
    try std.testing.expectEqual(@as(f64, 8 + 28 + 9 + 28), menuHeight(&items, false));
    try std.testing.expectEqual(@as(f64, 8 + 28 + 28 + 9 + 28), menuHeight(&items, true));
    var many: [20]MenuItem = undefined;
    for (&many) |*m| m.* = .{ .title = "x" };
    try std.testing.expectEqual(menu_max, menuSize(&many, false).h);
    try std.testing.expectEqual(menu_w, menuSize(&many, false).w);
}

test "menu hit testing skips rules and disabled rows and finds Back" {
    const items = [_]MenuItem{ .{ .title = "A" }, .{ .rule = true }, .{ .title = "B", .enabled = false }, .{ .title = "C" } };
    try std.testing.expectEqual(MenuHit.none, menuHit(&items, false, 2));
    try std.testing.expectEqual(MenuHit{ .item = 0 }, menuHit(&items, false, 10));
    try std.testing.expectEqual(MenuHit.none, menuHit(&items, false, 4 + 28 + 4));
    try std.testing.expectEqual(MenuHit.none, menuHit(&items, false, 4 + 28 + 9 + 10));
    try std.testing.expectEqual(MenuHit{ .item = 3 }, menuHit(&items, false, 4 + 28 + 9 + 28 + 5));
    try std.testing.expectEqual(MenuHit.back, menuHit(&items, true, 10));
    try std.testing.expectEqual(MenuHit{ .item = 0 }, menuHit(&items, true, 4 + 28 + 5));
    try std.testing.expectEqual(MenuHit.none, menuHit(&items, false, 500));
}

test "menu keyboard moves over actionable rows and wraps" {
    const items = [_]MenuItem{ .{ .title = "A" }, .{ .rule = true }, .{ .title = "B", .enabled = false }, .{ .title = "C" } };
    try std.testing.expectEqual(@as(?usize, 0), menuNext(&items, null, 1));
    try std.testing.expectEqual(@as(?usize, 3), menuNext(&items, null, -1));
    try std.testing.expectEqual(@as(?usize, 3), menuNext(&items, 0, 1));
    try std.testing.expectEqual(@as(?usize, 0), menuNext(&items, 3, 1));
    try std.testing.expectEqual(@as(?usize, 0), menuNext(&items, 3, -1));
    const none = [_]MenuItem{.{ .rule = true }};
    try std.testing.expectEqual(@as(?usize, null), menuNext(&none, null, 1));
    try std.testing.expectEqual(@as(?usize, 3), menuTypeSelect(&items, 'c'));
    try std.testing.expectEqual(@as(?usize, null), menuTypeSelect(&items, 'b'));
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

test "history panel width and modal rectangle follow the reference design" {
    try std.testing.expectEqual(@as(f64, 380), historyPanelWidth(900));
    try std.testing.expectEqual(@as(f64, 284), historyPanelWidth(300));
    try std.testing.expectEqual(@as(f64, 200), historyPanelWidth(100));
    const m = modalRect(.{ .x = 0, .y = 0, .w = 900, .h = 700 });
    try std.testing.expectEqual(@as(f64, 876), m.w);
    try std.testing.expectEqual(@as(f64, 676), m.h);
    try std.testing.expectEqual(@as(f64, 12), m.x);
    const small = modalRect(.{ .x = 0, .y = 0, .w = 400, .h = 300 });
    try std.testing.expectEqual(@as(f64, 400), small.w);
}

test "dialog buttons: all trailing in order, minimum width, hit testing" {
    const card = centered(confirm_w, 200, .{ .x = 0, .y = 0, .w = 900, .h = 700 });
    const l = buttonRow(card, card.y + 150, &.{ 40, 100, 60 });
    try std.testing.expectEqual(@as(usize, 3), l.n);
    try std.testing.expectEqual(card.x + card.w - confirm_pad, l.rects[2].x + l.rects[2].w);
    try std.testing.expectEqual(l.rects[1].x + l.rects[1].w + look.dialog.button_gap, l.rects[2].x);
    try std.testing.expect(l.rects[0].x > card.x + card.w / 2 - 200);
    try std.testing.expect(l.rects[0].x + l.rects[0].w < l.rects[1].x);
    try std.testing.expectEqual(look.dialog.button_min_w, l.rects[0].w);
    const one = buttonRow(card, 0, &.{12});
    try std.testing.expectEqual(card.x + card.w - confirm_pad, one.rects[0].x + one.rects[0].w);
    const mid = Point{ .x = l.rects[1].x + 2, .y = l.rects[1].y + 2 };
    try std.testing.expectEqual(@as(?usize, 1), buttonAt(l, mid));
    try std.testing.expectEqual(@as(?usize, null), buttonAt(l, .{ .x = 0, .y = 0 }));
}

test "confirm card grows with its body, list and input" {
    try std.testing.expect(confirmHeight(3, 0, false) > confirmHeight(1, 0, false));
    try std.testing.expect(confirmHeight(1, 100, false) > confirmHeight(1, 0, false));
    try std.testing.expect(confirmHeight(1, 0, true) > confirmHeight(1, 0, false));
}

test "corner mark arms follow the card size and grow from the arc's middle" {
    // A 280 by 200 panel: the arm is capped at 20.
    try std.testing.expectEqual(@as(f64, 20), markArm(280, 200, 12));
    // A 42 point card: 30 percent of the shorter side is less than the arc plus 2, so the arc wins.
    try std.testing.expectApproxEqAbs(@as(f64, 13.25), markArm(280, 42, 12), 0.01);
    var pts: [max_mark_points]Point = undefined;
    // Not shown yet: nothing to draw.
    try std.testing.expectEqual(@as(usize, 0), cornerMark(.top_leading, 280, 200, 12, 0, &pts));
    // Fully shown: from 20 down the left edge to 20 along the top edge, inside the 0.75 inset.
    const n = cornerMark(.top_leading, 280, 200, 12, 1, &pts);
    try std.testing.expect(n >= 3);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), pts[0].x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75 + 20), pts[0].y, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75 + 20), pts[n - 1].x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.75), pts[n - 1].y, 0.001);
    // Half shown: shorter, and the ends move toward the arc.
    const half = cornerMark(.top_leading, 280, 200, 12, 0.5, &pts);
    try std.testing.expect(half >= 2);
    try std.testing.expect(pts[0].y < 0.75 + 20 and pts[0].y > 0.75 + 5);
    // The opposite corner is mirrored.
    _ = cornerMark(.bottom_trailing, 280, 200, 12, 1, &pts);
    try std.testing.expectApproxEqAbs(@as(f64, 280 - 0.75), pts[0].x, 0.001);
}

test "mark progress eases out and reduce motion shows it at once" {
    try std.testing.expectEqual(@as(f64, 0), markProgress(0, false));
    try std.testing.expect(markProgress(90, false) > 0.5);
    try std.testing.expectEqual(@as(f64, 1), markProgress(180, false));
    try std.testing.expectEqual(@as(f64, 1), markProgress(0, true));
}

test "P1: the dropdown follows its button, stays inside the window and shrinks in a narrow or short one" {
    const wide = dropdownRect(1200, 800, 40, 900, 5);
    try std.testing.expectEqual(@as(f64, 560), wide.x);
    try std.testing.expectEqual(@as(f64, 340), wide.w);
    // A button near the left edge clamps to 8 points.
    try std.testing.expectEqual(@as(f64, 8), dropdownRect(1200, 800, 40, 100, 5).x);
    // A button past the right edge clamps so the card ends 8 points inside.
    const right = dropdownRect(1200, 800, 40, 1500, 5);
    try std.testing.expectEqual(@as(f64, 1200 - 340 - 8), right.x);
    // A 300 wide window: the card is window less 16, but not under 200.
    try std.testing.expectEqual(@as(f64, 284), dropdownRect(300, 800, 40, 300, 5).w);
    try std.testing.expectEqual(@as(f64, 200), dropdownRect(150, 800, 40, 150, 5).w);
    // Many lines never exceed 520, nor the room under the title row.
    try std.testing.expect(dropdownRect(1200, 800, 40, 900, 500).h <= 520);
    try std.testing.expect(dropdownRect(1200, 200, 40, 900, 500).h <= 200 - 40);
}

test "H2: the wide popover follows its button, clamps to the window and keeps room for the pane" {
    const r = wideHistoryRect(1400, 800, 40, 1300, 3, 0, 0);
    try std.testing.expectEqual(@as(f64, 680), r.w);
    try std.testing.expectEqual(@as(f64, 620), r.x);
    try std.testing.expect(r.h >= 320);
    // A small window: the card is the window less 16 and has no pane, so it hugs its rows.
    const small = wideHistoryRect(400, 600, 40, 400, 1, 0, 0);
    try std.testing.expectEqual(@as(f64, 384), small.w);
    try std.testing.expect(small.h < 320);
    try std.testing.expectEqual(@as(f64, 8), small.x);
    // Never taller than the room under the title row.
    try std.testing.expect(wideHistoryRect(1400, 300, 40, 1300, 100, 0, 0).h <= 300 - 40);
}

test "wide history rect never has a negative height in a tiny window" {
    const r = wideHistoryRect(600, 60, 50, 590, 3, 0, 0);
    try std.testing.expect(r.h >= 0);
}
