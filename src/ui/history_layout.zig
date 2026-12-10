//! Pure layout of the history panel and modal: row positions with scrolling, the three
//! hover icons of a panel row, the checkbox of a modal row, the wide column rules and the date text.
//! ui/historyui.zig draws and handles events; every number it hits tests with comes from here.
const std = @import("std");
const look = @import("look.zig");

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };

fn sc(v: f64) f64 {
    return look.z(v);
}

pub fn scaled(v: f64) f64 {
    return sc(v);
}

// Sizes and line heights follow the whole-UI zoom, like the text; `Space` and `Inset` values do not (K3, L12).
pub fn pad() f64 {
    return look.space.lg;
}
pub fn gap() f64 {
    return look.space.md;
}
/// the reference design `Size.iconButtonSmall`-free control: a 12 pt line with `Space.xs` above and below (`.padding(.vertical, Space.xs)`).
pub fn iconBtnH() f64 {
    return @round(sc(look.font.label) * 1.25) + 2 * look.space.xs;
}
/// the reference design `searchBar`: `Inset.search` (8 above and below) around the tallest control, which is an icon button. `.panel(.well)`
/// adds no padding of its own (`Panel.swift`).
pub fn searchH() f64 {
    return iconBtnH() + 2 * look.history.search_v;
}
/// The modal's second row of extra filters (date, sort, folder, deleted): MeowTerm's, beyond the reference design.
pub fn filterH() f64 {
    return iconBtnH();
}
/// The panel's row of filter chips (this folder, all, Claude, Kiro) under the well, and the gap after it.
pub fn chipRowH() f64 {
    return filterH() + gap();
}
pub fn iconW() f64 {
    return sc(22);
}
/// the reference design `HistoryModal.swift:50,85-98`: `.padding(Space.lg)` around a header as tall as its close button.
pub fn modalHeaderH() f64 {
    return pad() + closeBox();
}
/// The header's centre line: the title and the close mark sit on it.
pub fn modalHeaderCy() f64 {
    return pad() + closeBox() / 2;
}
pub fn selectBarH() f64 {
    return sc(32);
}
/// The modal shows the folder and date columns and a detail strip from this width.
pub const wide_w: f64 = 760;
pub const detail_w: f64 = 260;
/// The checkbox symbol's box (`checkmark.square.fill` in `Chrome.body`).
pub fn checkbox() f64 {
    return sc(look.history.checkbox);
}
/// the reference design `HistoryModal.header`: the close button's box (`Size.iconButtonSmall`).
pub fn closeBox() f64 {
    return sc(look.history.close_box);
}

/// A row's fill starts this far from the list's edge, level with the search well (the reference design: the list sits inside the
/// panel's `.padding(Space.lg)`, `HistoryPanel.swift:113`, `HistoryModal.swift:50`).
pub fn rowInset() f64 {
    return pad();
}
/// Where a row's content starts: `Space.lg` inside the fill (`HistoryPanel.swift:349`).
pub fn rowContentX() f64 {
    return rowInset() + pad();
}
/// The fill's rect for the row at `y` in a list `list_w` wide.
pub fn rowFillRect(list_w: f64, y: f64) Rect {
    return .{ .x = rowInset(), .y = y, .w = list_w - 2 * rowInset(), .h = rowFillH() };
}

/// The panel keeps this much of the window below it.
pub const panel_bottom_margin: f64 = 12;

/// The 13 pt title's line, the 11 pt second line (folder, branch, messages, or the matching text) and
/// `history.row_pad_v` above and below: 44 at 100 percent, taller as the whole-UI zoom grows the text. The
/// panel and the modal share it. This is the fill's height; the next row starts `Space.xxs` lower.
pub fn rowFillH() f64 {
    return titleLineH() + metaLineH() + 2 * look.history.row_pad_v;
}

pub fn titleLineH() f64 {
    return @round(sc(look.font.body) * 1.25);
}

pub fn metaLineH() f64 {
    return @round(sc(look.font.caption) * 1.25);
}

/// Where the title's line and the second line are centred, for a row whose fill starts at `y`.
pub fn titleCy(y: f64) f64 {
    return y + look.history.row_pad_v + titleLineH() / 2;
}

pub fn metaCy(y: f64) f64 {
    return y + look.history.row_pad_v + titleLineH() + metaLineH() / 2;
}

/// Row pitch: the fill and the 2 pt line of ground under it.
pub fn rowH(modal: bool) f64 {
    _ = modal;
    return rowFillH() + look.space.xxs;
}

/// An icon button after the field: a 12 pt glyph with `Space.sm` left and right.
pub const icon_btn_pad: f64 = look.space.sm;
pub const icon_glyph: f64 = 14;

/// Place buttons of `widths` left to right so the last ends at `right`, `gap` apart, centred on `cy`.
/// Returns the left edge of the first.
pub fn iconStrip(out: []Rect, widths: []const f64, right: f64, cy: f64, between: f64) f64 {
    var x = right;
    var i = widths.len;
    while (i > 0) {
        i -= 1;
        x -= widths[i];
        out[i] = .{ .x = x, .y = cy - iconBtnH() / 2, .w = widths[i], .h = iconBtnH() };
        x -= between;
    }
    return x + between;
}

/// Width of an icon button: the glyph, and a label after it (the agent's name, the archived count).
pub fn iconBtnW(label_w: f64) f64 {
    return 2 * icon_btn_pad + sc(icon_glyph) + (if (label_w > 0) look.space.xs + label_w else 0);
}

/// Height of the panel: the search row, rows (hugging the list), padding; never more than `max_h`.
/// The empty list: a paw, a title, two lines of cause and a row of buttons.
pub const empty_list_h: f64 = 148;

pub fn panelHeight(rows: usize, max_h: f64) f64 {
    const head = pad() + searchH() + gap() + chipRowH();
    // the reference design: n rows and the 2 pt line between them (`HistoryPanel.swift:70-90`), none under the last.
    const list: f64 = if (rows == 0) sc(empty_list_h) else @as(f64, @floatFromInt(rows)) * rowH(false) - look.space.xxs;
    return @min(max_h, head + list + pad());
}

/// Extra room of the empty list when the per-agent states show (H6): one more line under the buttons.
pub const state_extra_h: f64 = 44;

/// Like `panelHeight`, for the redesigned popover: `extra_top` is the height of rows of chips under the first
/// one (the login and sort row, H3 and H4), `extra_empty` what the empty list needs besides `empty_list_h`.
pub fn panelHeightEx(rows: usize, max_h: f64, extra_top: f64, extra_empty: f64) f64 {
    const head = pad() + searchH() + gap() + chipRowH() + extra_top;
    const list: f64 = if (rows == 0) sc(empty_list_h) + extra_empty else @as(f64, @floatFromInt(rows)) * rowH(false) - look.space.xxs;
    return @min(max_h, head + list + pad());
}

pub const ListGeom = struct { top: f64, h: f64 };

pub fn panelList(h: f64) ListGeom {
    const top = pad() + searchH() + gap() + chipRowH();
    return .{ .top = top, .h = @max(0, h - top - pad()) };
}

/// `panelList` with `extra_top` more height of chip rows above the list.
pub fn panelListEx(h: f64, extra_top: f64) ListGeom {
    const top = pad() + searchH() + gap() + chipRowH() + extra_top;
    return .{ .top = top, .h = @max(0, h - top - pad()) };
}

pub fn modalList(h: f64, has_banner: bool) ListGeom {
    const top = modalHeaderH() + gap() + searchH() + gap() + filterH() + gap() + selectBarH() + gap() + (if (has_banner) sc(22) else 0);
    return .{ .top = top, .h = @max(0, h - top - pad()) };
}

/// The row under `y` (in the view), or null. `scroll` is how far the list is scrolled.
/// `line` is the line of ground under a row's fill, which is not part of the row (R6).
pub fn rowAt(y: f64, g: ListGeom, scroll: f64, row_h: f64, line: f64, n: usize) ?usize {
    if (y < g.top or y >= g.top + g.h) return null;
    const at = y - g.top + scroll;
    if (@mod(at, row_h) >= row_h - line) return null;
    const i: usize = @intFromFloat(@floor(at / row_h));
    return if (i < n) i else null;
}

pub fn rowTop(i: usize, g: ListGeom, scroll: f64, row_h: f64) f64 {
    return g.top + @as(f64, @floatFromInt(i)) * row_h - scroll;
}

pub fn maxScroll(n: usize, g: ListGeom, row_h: f64) f64 {
    return @max(0, @as(f64, @floatFromInt(n)) * row_h - g.h);
}

/// Scroll so that row `i` is inside the list.
pub fn scrollTo(i: usize, g: ListGeom, scroll: f64, row_h: f64) f64 {
    const top = @as(f64, @floatFromInt(i)) * row_h;
    if (top < scroll) return top;
    if (top + row_h > scroll + g.h) return top + row_h - g.h;
    return scroll;
}

/// H2: the wide popover is up to 680 wide, never wider than the window less 8 on each side, never under 200.
pub const wide_pop_w: f64 = 680;
/// The detail pane of the wide popover, and the width from which the popover has one. Narrower, the list fills it.
pub const pane_w: f64 = 230;
pub const pane_min_w: f64 = 560;
/// The wide popover is at least this tall (when the window allows) so the pane has room for its rows and buttons.
pub const pane_min_h: f64 = 320;

pub fn popWidth(win_w: f64) f64 {
    return @min(wide_pop_w, @max(win_w - 16, 200));
}

pub fn popHasPane(w: f64) bool {
    return w >= pane_min_w;
}

/// The list's width in the wide popover: the pane takes the right.
pub fn paneListW(w: f64) f64 {
    return w - pane_w - pad();
}

/// The detail pane's rows (agent, folder, branch, session, created, updated) and where its two buttons sit.
pub const detail_rows: usize = 6;
pub fn detailButtonsY(top: f64) f64 {
    return top + 8 + 54 + @as(f64, @floatFromInt(detail_rows)) * 20 + 10;
}

/// H7: the buttons of a hovered row, left to right.
pub const HoverAction = enum { none, go, copy_id, open_folder, hide, acct };
pub const hover_actions = 4;
/// P2B: a fifth button at the row end, "Open this chat with another account". The panel sets it before it draws, from the
/// `acct-entry-history` setting and the number of logins; it takes room from the row's text on every row alike.
pub var acct_slot: bool = false;

pub fn hoverCount() usize {
    return if (acct_slot) hover_actions + 1 else hover_actions;
}

pub fn hoverLeft(list_w: f64) f64 {
    return list_w - rowInset() - look.history.trailing_actions - @as(f64, @floatFromInt(hoverCount())) * iconW();
}

pub fn hoverActionAt(x: f64, list_w: f64) HoverAction {
    const left = hoverLeft(list_w);
    if (x < left or x >= left + @as(f64, @floatFromInt(hoverCount())) * iconW()) return .none;
    return switch (@as(usize, @intFromFloat(@floor((x - left) / iconW())))) {
        0 => .go,
        1 => .copy_id,
        2 => .open_folder,
        3 => .hide,
        else => .acct,
    };
}

pub const RowAction = enum { none, rename, star, archive };

/// The three icons at the right of a hovered panel row: pencil, star, archive box, 22 wide each.
pub fn actionAt(x: f64, w: f64) RowAction {
    const right = w - rowInset() - look.history.trailing_actions;
    if (x > right or x < right - 3 * iconW()) return .none;
    const i: usize = @intFromFloat(@floor((x - (right - 3 * iconW())) / iconW()));
    return switch (i) {
        0 => .rename,
        1 => .star,
        else => .archive,
    };
}

/// A modal row's checkbox: the box and a little room around it.
pub fn checkboxHit(x: f64) bool {
    return x >= rowContentX() and x < rowContentX() + checkbox() + gap();
}

pub fn wide(w: f64) bool {
    return w >= wide_w;
}

/// The list's width in the modal: the detail strip takes the right when the modal is wide.
pub fn modalListW(w: f64) f64 {
    return if (wide(w)) w - detail_w - pad() else w;
}

/// The modal's search well: the width of the list less the padding on both sides.
pub fn modalWellW(w: f64) f64 {
    return modalListW(w) - 2 * pad();
}

/// Where the title text starts in a row: after the checkbox (modal), the logo and its gap.
pub fn titleX(modal: bool) f64 {
    return rowContentX() + (if (modal) checkbox() + gap() else 0) + sc(look.history.logo) + look.history.logo_gap;
}

/// "2026-12-01 10:43" (UTC) for the detail strip. Empty when `t` is 0.
pub fn dateText(buf: []u8, t: i64) []const u8 {
    if (t <= 0) return "";
    const days = @divFloor(t, 86400);
    const secs = @mod(t, 86400);
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const y = yoe + era * 400;
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const year = if (m <= 2) y + 1 else y;
    const uy: u32 = @intCast(year);
    const um: u32 = @intCast(m);
    const ud: u32 = @intCast(d);
    const uh: u32 = @intCast(@divFloor(secs, 3600));
    const umin: u32 = @intCast(@divFloor(@mod(secs, 3600), 60));
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{ uy, um, ud, uh, umin }) catch "";
}

test "panel height hugs the rows and stops at the window" {
    try std.testing.expectEqual(pad() + 39 + 8 + 23 + 8 + sc(empty_list_h) + pad(), panelHeight(0, 1000));
    try std.testing.expectEqual(pad() + 39 + 8 + 23 + 8 + 3 * 46 - 2 + pad(), panelHeight(3, 1000));
    try std.testing.expectEqual(@as(f64, 300), panelHeight(100, 300));
}

test "the search well is Inset.search around an icon button: 8 + 23 + 8" {
    try std.testing.expectEqual(@as(f64, 23), iconBtnH());
    try std.testing.expectEqual(@as(f64, 39), searchH());
    look.scale = 1.3;
    defer look.scale = 1;
    // 12 x 1.3 = 15.6 -> 20 line, 5.2 above and below, wells grow with the text
    try std.testing.expectEqual(@round(15.6 * 1.25) + 8, iconBtnH());
    try std.testing.expectEqual(iconBtnH() + 16, searchH());
    try std.testing.expectEqual(@as(f64, 10), pad()); // Space does not scale
    try std.testing.expectApproxEqAbs(@as(f64, 10 + 26 * 1.3), modalHeaderH(), 0.001); // padding 10 + the close box, which follows the zoom
}

test "a row fill is 44 at 100 percent, the pitch adds 2, both follow the zoom" {
    try std.testing.expectEqual(@as(f64, 44), rowFillH());
    try std.testing.expectEqual(@as(f64, 46), rowH(false));
    try std.testing.expectEqual(rowH(false), rowH(true));
    try std.testing.expect(titleCy(0) < metaCy(0) and metaCy(0) < rowFillH());
    look.scale = 1.3;
    defer look.scale = 1;
    try std.testing.expectEqual(@as(f64, 21 + 18 + 14 + 2), rowH(true));
}

test "icon buttons end at the right edge, one gap apart" {
    var r: [3]Rect = undefined;
    const ws = [_]f64{ iconBtnW(0), iconBtnW(0), iconBtnW(10) };
    const left = iconStrip(&r, &ws, 300, 40, 8);
    try std.testing.expectEqual(@as(f64, 300), r[2].x + r[2].w);
    try std.testing.expectEqual(r[1].x + r[1].w + 8, r[2].x);
    try std.testing.expectEqual(left, r[0].x);
    try std.testing.expectEqual(@as(f64, 40 - 11.5), r[0].y);
}

test "rows: hit testing with scroll, scroll limits and keeping a row in view" {
    const g = ListGeom{ .top = 100, .h = 84 };
    try std.testing.expectEqual(@as(?usize, 0), rowAt(101, g, 0, 28, 0, 10));
    try std.testing.expectEqual(@as(?usize, 1), rowAt(129, g, 0, 28, 0, 10));
    try std.testing.expectEqual(@as(?usize, 3), rowAt(101, g, 84, 28, 0, 10));
    try std.testing.expectEqual(@as(?usize, null), rowAt(99, g, 0, 28, 0, 10));
    try std.testing.expectEqual(@as(?usize, null), rowAt(184, g, 0, 28, 0, 10));
    try std.testing.expectEqual(@as(?usize, null), rowAt(170, g, 0, 28, 0, 2));
    // R6: the 2 pt line under a row's fill is no row.
    try std.testing.expectEqual(@as(?usize, 0), rowAt(125, g, 0, 28, 2, 10));
    try std.testing.expectEqual(@as(?usize, null), rowAt(126, g, 0, 28, 2, 10));
    try std.testing.expectEqual(@as(?usize, null), rowAt(127, g, 0, 28, 2, 10));
    try std.testing.expectEqual(@as(?usize, 1), rowAt(128, g, 0, 28, 2, 10));
    try std.testing.expectEqual(@as(f64, 100 - 28 + 28), rowTop(1, g, 28, 28));
    try std.testing.expectEqual(@as(f64, 10 * 28 - 84), maxScroll(10, g, 28));
    try std.testing.expectEqual(@as(f64, 0), maxScroll(2, g, 28));
    try std.testing.expectEqual(@as(f64, 0), scrollTo(0, g, 56, 28));
    try std.testing.expectEqual(@as(f64, 5 * 28 + 28 - 84), scrollTo(5, g, 0, 28));
    try std.testing.expectEqual(@as(f64, 28), scrollTo(1, g, 28, 28));
}

test "the three row icons sit at the right edge and a checkbox at the left" {
    const w: f64 = 380;
    const right = w - rowInset() - look.history.trailing_actions;
    try std.testing.expectEqual(RowAction.none, actionAt(right - 3 * iconW() - 1, w));
    try std.testing.expectEqual(RowAction.rename, actionAt(right - 3 * iconW() + 1, w));
    try std.testing.expectEqual(RowAction.star, actionAt(right - 2 * iconW() + 1, w));
    try std.testing.expectEqual(RowAction.archive, actionAt(right - 1, w));
    try std.testing.expectEqual(RowAction.none, actionAt(right + 1, w));
    try std.testing.expect(checkboxHit(rowContentX() + 2));
    try std.testing.expect(!checkboxHit(rowContentX() + checkbox() + 9));
}

test "the title starts after the logo, and after the checkbox in the modal" {
    try std.testing.expectEqual(@as(f64, 20 + 13 + 8), titleX(false));
    try std.testing.expectEqual(@as(f64, 20 + 14 + 8 + 13 + 8), titleX(true));
}

test "the modal list loses the detail strip's width only when wide" {
    try std.testing.expect(!wide(700));
    try std.testing.expect(wide(760));
    try std.testing.expectEqual(@as(f64, 600), modalListW(600));
    try std.testing.expectEqual(@as(f64, 876 - detail_w - pad()), modalListW(876));
    try std.testing.expectEqual(@as(f64, 876 - detail_w - 3 * 10), modalWellW(876));
    const g = modalList(676, false);
    try std.testing.expect(g.top > modalHeaderH() and g.h > 300);
    try std.testing.expectEqual(@as(f64, 22), modalList(676, true).top - g.top);
}

test "date text is UTC with zero padding" {
    var b: [24]u8 = undefined;
    try std.testing.expectEqualStrings("2025-12-01 09:43", dateText(&b, 1764582189));
    try std.testing.expectEqualStrings("1970-01-01 00:00", dateText(&b, 1));
    try std.testing.expectEqualStrings("", dateText(&b, 0));
    try std.testing.expectEqualStrings("2024-02-29 23:59", dateText(&b, 1709251199));
}

test "N25: the fill starts at the well's edge, content 10 inside it, right icons 10 from the fill" {
    const r = rowFillRect(300, 50);
    try std.testing.expectEqual(@as(f64, 10), r.x);
    try std.testing.expectEqual(@as(f64, 280), r.w);
    try std.testing.expectEqual(@as(f64, 20), rowContentX());
    try std.testing.expectEqual(@as(f64, 20 + 14 + 8 + 13 + 8), titleX(true)); // checkbox, gap, logo, gap
    try std.testing.expectEqual(@as(f64, 20 + 13 + 8), titleX(false));
    // checkbox hit starts at the content edge, not at the fill
    try std.testing.expect(!checkboxHit(15));
    try std.testing.expect(checkboxHit(21));
    try std.testing.expect(!checkboxHit(20 + 14 + 8));
}

test "N25: the hover icons end 4 inside the fill's right edge" {
    // fill ends at 290, icons end at 286 and take 3 x 22
    try std.testing.expectEqual(RowAction.archive, actionAt(285, 300));
    try std.testing.expectEqual(RowAction.none, actionAt(287, 300));
    try std.testing.expectEqual(RowAction.rename, actionAt(286 - 66 + 1, 300));
    try std.testing.expectEqual(RowAction.none, actionAt(286 - 66 - 1, 300));
}

test "N32: the header is the close box under 10 of padding, the well follows at +8" {
    try std.testing.expectEqual(@as(f64, 23), modalHeaderCy());
    try std.testing.expectEqual(@as(f64, 44), modalHeaderH() + gap());
}

test "H2: the wide popover is 680, clamps to the window and has a pane only when wide enough" {
    try std.testing.expectEqual(@as(f64, 680), popWidth(1400));
    try std.testing.expectEqual(@as(f64, 484), popWidth(500));
    try std.testing.expectEqual(@as(f64, 200), popWidth(100));
    try std.testing.expect(popHasPane(popWidth(1400)));
    try std.testing.expect(!popHasPane(popWidth(500)));
    try std.testing.expectEqual(@as(f64, 680 - pane_w - pad()), paneListW(680));
}

test "extra chip rows and the state line add height and the window still caps it" {
    try std.testing.expectEqual(panelHeight(3, 1000) + chipRowH(), panelHeightEx(3, 1000, chipRowH(), 0));
    try std.testing.expectEqual(panelHeight(0, 1000) + state_extra_h, panelHeightEx(0, 1000, 0, state_extra_h));
    try std.testing.expectEqual(@as(f64, 300), panelHeightEx(100, 300, chipRowH(), 0));
    try std.testing.expectEqual(panelList(400).top + chipRowH(), panelListEx(400, chipRowH()).top);
}

test "H7: four hover buttons end 4 inside the row's right edge" {
    const w: f64 = 440;
    const left = hoverLeft(w);
    try std.testing.expectEqual(HoverAction.none, hoverActionAt(left - 1, w));
    try std.testing.expectEqual(HoverAction.go, hoverActionAt(left + 1, w));
    try std.testing.expectEqual(HoverAction.copy_id, hoverActionAt(left + iconW() + 1, w));
    try std.testing.expectEqual(HoverAction.open_folder, hoverActionAt(left + 2 * iconW() + 1, w));
    try std.testing.expectEqual(HoverAction.hide, hoverActionAt(left + 4 * iconW() - 1, w));
    try std.testing.expectEqual(HoverAction.none, hoverActionAt(left + 4 * iconW() + 1, w));
    // With the account button the row has a fifth slot at its end.
    acct_slot = true;
    defer acct_slot = false;
    const left5 = hoverLeft(w);
    try std.testing.expect(left5 < left);
    try std.testing.expectEqual(HoverAction.hide, hoverActionAt(left5 + 3 * iconW() + 1, w));
    try std.testing.expectEqual(HoverAction.acct, hoverActionAt(left5 + 4 * iconW() + 1, w));
    try std.testing.expectEqual(HoverAction.none, hoverActionAt(left5 + 5 * iconW() + 1, w));
}

test "the detail buttons sit under the six rows" {
    try std.testing.expectEqual(@as(f64, 100 + 8 + 54 + 120 + 10), detailButtonsY(100));
}

test "the state line height follows the zoom like production passes it" {
    look.scale = 1.3;
    defer look.scale = 1;
    const e = scaled(state_extra_h);
    try std.testing.expect(e > state_extra_h);
    try std.testing.expectApproxEqAbs(panelHeight(0, 1000) + e, panelHeightEx(0, 1000, 0, e), 0.001);
}
