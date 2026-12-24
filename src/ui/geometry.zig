//! Sidebar and title row arithmetic: which row a pointer is over and which part of it, and where the buttons of the title row
//! sit. All in the view's own top-down coordinates, with no stored frames and at the current zoom (`look.z`).
const std = @import("std");

const look = @import("look.zig");
const ws = @import("../model/workspace.zig");
const config = @import("../app/config.zig");

pub const drag_threshold = look.sidebar.drag_threshold;
pub const dwell_ms = look.timing.dwell_ms;

/// What the row heights depend on. The sidebar of the window being drawn or hit-tested sets it first, because tab and group ids
/// are only unique inside one window.
var kind: config.SidebarRows = .two_lines;
var find_open = false;
/// The most tabs that can start a project run, and the most folded groups, that one window lists.
pub const max_ids = 256;
var folded_buf: [max_ids]ws.Id = undefined;
var folded_len: usize = 0;
var head_buf: [max_ids]ws.Id = undefined;
var head_len: usize = 0;

/// `find`: the type-to-find field takes a line above the rows.
pub fn setRows(k: config.SidebarRows, find: bool) void {
    kind = k;
    find_open = find;
}

/// The folded groups: in the icon rail their heading is the group's mark, because no tab of theirs shows.
pub fn setFolded(ids: []const ws.Id) void {
    folded_len = @min(ids.len, max_ids);
    @memcpy(folded_buf[0..folded_len], ids[0..folded_len]);
}

/// The tabs that start a section of one-line rows (a project, or the pinned tabs). A section's heading belongs to no row.
pub fn setHeadings(ids: []const ws.Id) void {
    head_len = @min(ids.len, max_ids);
    @memcpy(head_buf[0..head_len], ids[0..head_len]);
}

fn has(buf: []const ws.Id, id: ws.Id) bool {
    return std.mem.indexOfScalar(ws.Id, buf, id) != null;
}

/// Top edge of the first row.
pub fn listTop() f64 {
    return look.z(look.tab.list_top + (if (find_open) look.sidebar.find_h + look.space.xs else 0));
}

pub fn rowGap() f64 {
    return look.z(if (kind == .one_line) look.tab.one_gap else look.sidebar.row_gap);
}

/// Left edge of a row, and its width in a sidebar `width` wide. The gap between the sidebar and the terminal is outside the
/// sidebar, so a row runs to the sidebar's right edge and the icon rail centres its tiles over both.
pub fn rowX(width: f64) f64 {
    return if (kind == .icons) (width + look.z(look.space.panel_inset) - rowW(width)) / 2 else look.z(look.sidebar.list_pad);
}

pub fn rowW(width: f64) f64 {
    return if (kind == .icons) look.z(look.tab.icon_h) else @max(0, width - look.z(look.sidebar.list_pad));
}

/// Space above row `i` that belongs to no row: a section's heading, or the room above a group.
pub fn headingH(rows: []const ws.Row, i: usize) f64 {
    if (i >= rows.len) return 0;
    const above: f64 = if (i == 0) 0 else if (kind == .icons) look.tab.rail_head_gap else look.tab.head_gap;
    return look.z(switch (rows[i]) {
        .header => above,
        .tab => |id| if (kind == .one_line and has(head_buf[0..head_len], id)) above + look.tab.head_h + look.tab.one_gap else 0,
    });
}

pub fn rowHeight(rows: []const ws.Row, i: usize) f64 {
    const tab_h: f64 = switch (kind) {
        .two_lines => look.tab.two_h,
        .one_line => look.tab.one_h,
        .icons => look.tab.icon_h,
    };
    if (i >= rows.len) return look.z(tab_h);
    return look.z(switch (rows[i]) {
        .header => |g| if (kind == .icons and !has(folded_buf[0..folded_len], g)) look.tab.rail_head_h else look.tab.head_h,
        .tab => tab_h,
    });
}

/// Distance from the top of one row to the top of the next.
pub fn pitch(rows: []const ws.Row, i: usize) f64 {
    return headingH(rows, i) + rowHeight(rows, i) + rowGap();
}

pub const Zone = enum { before, onto, after };

pub const Target = struct { row: usize, zone: Zone };

/// Top edge of a row, in view coordinates. `row == rows.len` gives the end of the list.
pub fn rowTop(rows: []const ws.Row, row: usize, scroll: f64) f64 {
    var y = listTop();
    for (0..@min(row, rows.len)) |k| y += pitch(rows, k);
    return y + headingH(rows, row) - scroll;
}

/// The row under `y` and the part of it. A pointer below the last row gives `row == rows.len`.
pub fn targetAt(y: f64, scroll: f64, rows: []const ws.Row) Target {
    const rel = y - listTop() + scroll;
    if (rel < 0) return .{ .row = 0, .zone = .before };
    var top: f64 = 0;
    for (rows, 0..) |_, k| {
        const p = pitch(rows, k);
        if (rel < top + p) {
            const hh = headingH(rows, k);
            if (rel < top + hh) return .{ .row = k, .zone = .before };
            const frac = (rel - top - hh) / (p - hh);
            return .{ .row = k, .zone = if (frac < 0.25) .before else if (frac > 0.75) .after else .onto };
        }
        top += p;
    }
    return .{ .row = rows.len, .zone = .before };
}

/// The row a pointer is on. The gap between two rows belongs to no row.
pub fn rowAt(y: f64, scroll: f64, rows: []const ws.Row) ?usize {
    if (y < listTop()) return null;
    const t = targetAt(y, scroll, rows);
    if (t.row >= rows.len) return null;
    const top = rowTop(rows, t.row, scroll);
    return if (y >= top and y < top + rowHeight(rows, t.row)) t.row else null;
}

pub fn dragStarted(dx: f64, dy: f64) bool {
    return dx * dx + dy * dy >= drag_threshold * drag_threshold;
}

pub fn maxScroll(rows: []const ws.Row, view_h: f64) f64 {
    return @max(0, rowTop(rows, rows.len, 0) + look.z(look.space.md) - view_h);
}

/// The close mark's hit area at the right end of a row, in a sidebar `width` wide.
pub fn closeHitX(width: f64, x: f64) bool {
    const c = rowX(width) + rowW(width) - look.z(look.tab.close_from_right);
    return @abs(x - c) <= look.z(look.sidebar.close_hit) / 2;
}

pub const Part = enum { none, body, close };
pub const Hit = struct { row: usize = 0, part: Part = .none };

/// What is under a point of the sidebar: a row, a tab's close mark, or nothing. The icon rail has no close marks, and a
/// group closes from its menu.
pub fn hit(rows: []const ws.Row, width: f64, x: f64, y: f64, scroll: f64) Hit {
    const row = rowAt(y, scroll, rows) orelse return .{};
    if (x < rowX(width) or x >= rowX(width) + rowW(width)) return .{};
    if (kind != .icons and rows[row] == .tab and closeHitX(width, x)) return .{ .row = row, .part = .close };
    return .{ .row = row, .part = .body };
}

/// M3: how far the macOS title bar reaches down over a full-screen window, from the part of it that
/// shows (`shown_min_y`, `shown_h`) and the window's top edge. 0 while it is slid out of sight.
pub fn titleReach(window_max_y: f64, shown_min_y: f64, shown_h: f64) f64 {
    if (shown_h < 0.5) return 0;
    return @round(@max(0, window_max_y - shown_min_y));
}

test "title bar reach: hidden, half way, fully shown" {
    try std.testing.expectEqual(@as(f64, 0), titleReach(1000, 1000, 0));
    try std.testing.expectEqual(@as(f64, 14), titleReach(1000, 986, 14));
    try std.testing.expectEqual(@as(f64, 28), titleReach(1000, 972.4, 28));
}

// The title row: 40 points across the window. With the sidebar: the sidebar toggle and + end where the sidebar ends, then the title.
// With the tabs on top: the strip, then +. At the right end of both: the agent pill, the usage, History, the bell, Keep Mac awake,
// Settings and the More button.

pub fn titleRowH() f64 {
    return look.z(look.title_row.h);
}

pub const TitleButton = enum {
    side,
    new_tab,
    waiting,
    usage,
    history,
    bell,
    awake,
    settings,
    more,
};

/// Every button of the row, from left to right.
pub const title_buttons = std.enums.values(TitleButton);
/// The icons at the right end that a narrow window moves into the More menu, the first one first.
pub const title_leave = [_]TitleButton{ .awake, .bell, .settings, .history };

/// What the row looks like now. `titlerow.sync` sets it before the row is drawn or hit.
pub const Title = struct {
    /// The sidebar layout, and the sidebar's width (0 while it is hidden).
    sidebar: bool = true,
    side_w: f64 = 0,
    /// Left edge of + in the top layout: it follows the last tab.
    plus_x: f64 = 0,
    /// Widths of the pills; 0 is not shown.
    waiting_w: f64 = 0,
    usage_w: f64 = 0,
    /// Which of the icons `title_leave` have their own button; the others are entries of the More menu.
    icons: std.EnumSet(TitleButton) = .empty,
    /// No traffic lights, so the row starts 10 in, not 82.
    full_screen: bool = false,
};
var title: Title = .{};

pub fn setTitle(t: Title) void {
    title = t;
}

/// Where the row begins: after the traffic lights.
pub fn rowInsetX() f64 {
    return look.z(if (title.full_screen) look.title_row.lights_inset_full else look.title_row.lights_inset);
}

pub fn titleButtonW(b: TitleButton) f64 {
    return switch (b) {
        .side => if (title.sidebar) look.z(look.title_row.button) else 0,
        .waiting => title.waiting_w,
        .usage => title.usage_w,
        .history, .bell, .awake, .settings => if (title.icons.contains(b)) look.z(look.title_row.button) else 0,
        .new_tab, .more => look.z(look.title_row.button),
    };
}

/// Left edge of a button in a row `width` wide.
pub fn titleButtonX(width: f64, b: TitleButton) f64 {
    const size = look.z(look.title_row.button);
    const gap = look.z(look.space.xs);
    // The sidebar's part of the row is never narrower than the lights and its two buttons.
    const side_end = @max(title.side_w, rowInsetX() + 2 * size + gap);
    return switch (b) {
        .new_tab => if (title.sidebar) side_end - size else title.plus_x,
        .side => side_end - 2 * size - gap,
        // The right end, from More inwards. A button that is not shown stands where the next one begins.
        else => blk: {
            var x = width - look.z(look.title_row.pad) - size;
            var i: usize = @backingInt(TitleButton.more);
            while (i > @backingInt(b)) {
                i -= 1;
                const w = titleButtonW(@fromBackingInt(@intCast(i)));
                if (w > 0) x -= gap + w;
            }
            break :blk x;
        },
    };
}

/// Where the title or the tab strip must end, clear of the pills (and, in the top layout, of + and the gap after it).
pub fn titleRoomEnd(width: f64) f64 {
    const pills = titleButtonX(width, .waiting) - look.z(look.space.xl);
    return if (title.sidebar) pills else pills - look.z(look.title_row.button) - look.z(look.space.xs);
}

pub fn titleButtonAt(width: f64, x: f64, y: f64) ?TitleButton {
    const size = look.z(look.title_row.button);
    const top = (titleRowH() - size) / 2;
    if (y < top or y >= top + size) return null;
    for (title_buttons) |b| {
        const bx = titleButtonX(width, b);
        const bw = titleButtonW(b);
        if (bw > 0 and x >= bx and x < bx + bw) return b;
    }
    return null;
}

const t_rows = [_]ws.Row{ .{ .header = 1 }, .{ .tab = 2 }, .{ .tab = 3 } };

fn resetRows() void {
    setRows(.two_lines, false);
    setHeadings(&.{});
    setFolded(&.{});
    look.scale = 1;
}

test "row heights of the three looks" {
    defer resetRows();
    const e = std.testing.expectEqual;
    try e(@as(f64, 49), pitch(&t_rows, 1));
    try e(@as(f64, 29), pitch(&t_rows, 0));
    try e(@as(f64, 4 + 29 + 49), rowTop(&t_rows, 2, 0));
    setRows(.one_line, false);
    try e(@as(f64, 34), pitch(&t_rows, 1));
    // A project heading takes its own line above the tab that starts the section.
    setHeadings(&.{3});
    try e(@as(f64, 5 + 26 + 2 + 32 + 2), pitch(&t_rows, 2));
    try std.testing.expect(rowAt(rowTop(&t_rows, 2, 0) - 10, 0, &t_rows) == null);
    // The rail draws a hairline for an open group and the group's mark for a folded one.
    setRows(.icons, false);
    try e(@as(f64, 40), rowHeight(&t_rows, 1));
    try e(look.tab.rail_head_h, rowHeight(&t_rows, 0));
    setFolded(&.{1});
    try e(@as(f64, 26), rowHeight(&t_rows, 0));
    look.scale = 1.4;
    try std.testing.expectApproxEqAbs(@as(f64, 56), rowHeight(&t_rows, 1), 1e-9);
}

test "the find field pushes the rows down" {
    defer resetRows();
    const plain = listTop();
    setRows(.two_lines, true);
    try std.testing.expectEqual(plain + 32, listTop());
}

test "row and zone come from arithmetic, with a scrolled list" {
    const rows = [_]ws.Row{ .{ .tab = 1 }, .{ .tab = 2 }, .{ .tab = 3 }, .{ .tab = 4 }, .{ .tab = 5 } };
    const top = listTop();
    const e = std.testing.expectEqual;
    try e(Target{ .row = 0, .zone = .before }, targetAt(top + 2, 0, &rows));
    try e(Target{ .row = 1, .zone = .onto }, targetAt(top + 49 + 20, 0, &rows));
    try e(Target{ .row = 1, .zone = .after }, targetAt(top + 2 * 49 - 3, 0, &rows));
    // Scrolled by two and a half pitches, the same pointer lands on a later row.
    try e(Target{ .row = 3, .zone = .onto }, targetAt(top + 45, 2.5 * 49, &rows));
    try e(Target{ .row = 5, .zone = .before }, targetAt(top + 5 * 49 + 10, 0, &rows));
    // Inside the 3 point gap under row 0 no row is hit; inside the row one is.
    try std.testing.expect(rowAt(top + 47, 0, &rows) == null);
    try e(@as(?usize, 0), rowAt(top + 44, 0, &rows));
}

test "hit: row body, close mark, no close mark on a group or in the rail" {
    defer resetRows();
    const e = std.testing.expectEqual;
    const y = rowTop(&t_rows, 1, 0) + 10;
    try e(Hit{ .row = 1, .part = .body }, hit(&t_rows, 220, 50, y, 0));
    try e(Hit{ .row = 1, .part = .close }, hit(&t_rows, 220, 204, y, 0));
    try e(Part.none, hit(&t_rows, 220, 4, y, 0).part);
    try e(Hit{ .row = 0, .part = .body }, hit(&t_rows, 220, 204, listTop() + 5, 0));
    setRows(.icons, false);
    try e(@as(f64, 10), rowX(52));
    try e(Part.body, hit(&t_rows, 52, 45, rowTop(&t_rows, 1, 0) + 10, 0).part);
}

test "scroll limit is the end of the list minus the view" {
    try std.testing.expectEqual(@as(f64, 0), maxScroll(&t_rows, 500));
    try std.testing.expectEqual(@as(f64, 4 + 29 + 2 * 49 + 8 - 100), maxScroll(&t_rows, 100));
}

test "drag starts at 4 points" {
    try std.testing.expect(!dragStarted(3, 0));
    try std.testing.expect(!dragStarted(2, 2));
    try std.testing.expect(dragStarted(0, 4));
    try std.testing.expect(dragStarted(3, 3));
}

test "the title row: sidebar layout, top layout, pills and full screen" {
    defer setTitle(.{});
    const e = std.testing.expectEqual;
    setTitle(.{ .side_w = 220 });
    // The toggle and + end where the sidebar ends; More is last, 8 from the edge.
    try e(@as(f64, 190), titleButtonX(900, .new_tab));
    try e(@as(f64, 156), titleButtonX(900, .side));
    try e(@as(f64, 862), titleButtonX(900, .more));
    try e(@as(?TitleButton, .side), titleButtonAt(900, 160, 20));
    try e(@as(?TitleButton, null), titleButtonAt(900, 160, 2));
    // The icon rail is narrower than the lights and the buttons.
    setTitle(.{ .side_w = 52 });
    try e(@as(f64, 82), titleButtonX(900, .side));
    setTitle(.{ .side_w = 52, .full_screen = true });
    try e(@as(f64, 10), titleButtonX(900, .side));
    // Pills push left, and a hidden one takes no room and answers nothing.
    setTitle(.{ .waiting_w = 90, .usage_w = 56 });
    try e(@as(f64, 862 - 4 - 56), titleButtonX(900, .usage));
    try e(@as(f64, 862 - 4 - 56 - 4 - 90), titleButtonX(900, .waiting));
    setTitle(.{ .waiting_w = 90 });
    try e(@as(f64, 862 - 4 - 90), titleButtonX(900, .waiting));
    // On top the strip ends before + and its gap; there is no sidebar toggle.
    setTitle(.{ .sidebar = false, .plus_x = 400 });
    try e(@as(f64, 862 - 12 - 34), titleRoomEnd(900));
    try e(@as(?TitleButton, .new_tab), titleButtonAt(900, 410, 20));
    try e(@as(f64, 0), titleButtonW(.side));
    // The icons stand between the pills and More; one that left takes no room.
    setTitle(.{ .waiting_w = 90, .icons = .initMany(&.{ .history, .bell, .awake, .settings }) });
    try e(@as(f64, 862 - 34), titleButtonX(900, .settings));
    try e(@as(f64, 862 - 4 * 34), titleButtonX(900, .history));
    try e(@as(f64, 862 - 4 * 34 - 94), titleButtonX(900, .waiting));
    try e(@as(?TitleButton, .bell), titleButtonAt(900, 862 - 3 * 34 + 5, 20));
    setTitle(.{ .icons = .initMany(&.{ .history, .settings }) });
    try e(@as(f64, 862 - 2 * 34), titleButtonX(900, .history));
    try e(@as(f64, 0), titleButtonW(.bell));
}

/// Height of the bottom panel for a content column `avail` points tall (R3). `configured` 0 is
/// automatic: 240 or 40 percent, whichever is larger. The panel never takes the last 120 points
/// of the content; a very short window gets the minimum or less, never a negative size.
pub fn panelHeight(avail: f64, configured: f64, maximized: bool) f64 {
    const most = @max(0, avail - look.z(look.panel.content_min_h));
    if (maximized) return most;
    const want = if (configured > 0) configured else @max(look.z(look.panel.default_h), avail * look.panel.default_fraction);
    return @min(@max(want, look.z(look.panel.min_h)), most);
}

test "panel height: automatic, configured, maximised, short window" {
    try std.testing.expectEqual(@as(f64, 240), panelHeight(500, 0, false));
    try std.testing.expectEqual(@as(f64, 400), panelHeight(1000, 0, false));
    try std.testing.expectEqual(@as(f64, 300), panelHeight(1000, 300, false));
    try std.testing.expectEqual(@as(f64, 120), panelHeight(1000, 50, false));
    try std.testing.expectEqual(@as(f64, 880), panelHeight(1000, 0, true));
    // Content keeps 120: 300 available leaves 180 for the panel at most.
    try std.testing.expectEqual(@as(f64, 180), panelHeight(300, 0, false));
    try std.testing.expectEqual(@as(f64, 0), panelHeight(100, 0, false));
}

// Bottom panel hit areas, in the panel view's own top-down coordinates (R3).

pub const PanelButton = enum { rename, new, maximize, close, delete };

/// The header of the bottom panel: an HStack of
/// spacing `md` and horizontal padding `md`: the "Terminal" label, the title and the pencil (or the name field while
/// renaming), "Exited"; then, at the right, plus, maximise, hide, a rule and the trash. Icon buttons are `button` wide.
pub const PanelHeader = struct {
    label_x: f64,
    title_x: f64,
    title_w: f64,
    /// Not drawn while the name field is open.
    pencil_x: f64,
    exited_x: f64,
    plus_x: f64,
    max_x: f64,
    hide_x: f64,
    rule_x: f64,
    trash_x: f64,
};

/// `label_tw`, `title_tw` (natural) and `exited_w` (0 when the shell is alive) are text widths. While `renaming` the
/// title is the field, at most `list_w * 2` wide.
pub fn panelHeader(width: f64, label_tw: f64, title_tw: f64, exited_w: f64, renaming: bool) PanelHeader {
    const md = look.z(look.space.md);
    const btn = look.z(look.panel.button);
    var h: PanelHeader = undefined;
    h.trash_x = width - md - btn;
    h.rule_x = h.trash_x - md - 1;
    h.hide_x = h.rule_x - md - btn;
    h.max_x = h.hide_x - md - btn;
    h.plus_x = h.max_x - md - btn;
    h.label_x = md;
    h.title_x = md + label_tw + md;
    // Room for the title: up to the plus button, less the spacer's two gaps, the pencil and "Exited".
    var room = h.plus_x - 2 * md - h.title_x;
    if (!renaming) room -= btn + md;
    if (exited_w > 0) room -= exited_w + md;
    room = @max(room, 0);
    h.title_w = if (renaming) @min(room, 2 * look.z(look.panel.list_w)) else @min(title_tw, room);
    h.pencil_x = h.title_x + h.title_w + md;
    h.exited_x = (if (renaming) h.title_x + h.title_w else h.pencil_x + btn) + md;
    return h;
}

/// The icon button of the header under `x` (the header is `header_h` tall), or null.
pub fn panelButtonAt(h: PanelHeader, renaming: bool, x: f64, y: f64) ?PanelButton {
    if (y < 0 or y >= look.z(look.panel.header_h)) return null;
    const btn = look.z(look.panel.button);
    const xs = [_]struct { x: f64, b: PanelButton }{
        .{ .x = h.plus_x, .b = .new },
        .{ .x = h.max_x, .b = .maximize },
        .{ .x = h.hide_x, .b = .close },
        .{ .x = h.trash_x, .b = .delete },
        .{ .x = h.pencil_x, .b = .rename },
    };
    for (xs) |e| {
        if (e.b == .rename and renaming) continue;
        if (x >= e.x and x < e.x + btn) return e.b;
    }
    return null;
}

/// The list at the right is shown from two shells on.
pub fn panelListWidth(count: usize) f64 {
    return if (count > 1) look.z(look.panel.list_w) else 0;
}

/// Where the shell surface sits inside the panel view (top-down, like the view): the text is inset from the sides
/// by `side`, from the header by `top` and from the bottom by `xs`.
pub fn panelTerm(width: f64, height: f64, count: usize) struct { x: f64, y: f64, w: f64, h: f64 } {
    const list = panelListWidth(count);
    // The rule beside the list is one more point.
    const list_all = if (list > 0) list + 1 else 0;
    const x = look.z(look.space.xxxl);
    const y = look.z(look.panel.header_h) + look.z(look.space.sm);
    return .{ .x = x, .y = y, .w = @max(width - list_all - 2 * x, 1), .h = @max(height - y - look.z(look.space.xs), 1) };
}

/// A shell row: the list's rows are `row_h` apart, the list pads `xs` (the row itself is `row_h - 2` tall).
pub fn panelRowRect(width: f64, i: usize, scroll: f64) struct { x: f64, y: f64, w: f64, h: f64 } {
    const xs = look.z(look.space.xs);
    return .{
        .x = width - look.z(look.panel.list_w) + xs,
        .y = look.z(look.panel.header_h) + xs + @as(f64, @floatFromInt(i)) * look.z(look.panel.row_h) - scroll,
        .w = look.z(look.panel.list_w) - 2 * xs,
        .h = look.z(look.panel.row_h) - 2,
    };
}

/// How far the list can scroll in a panel `height` tall with `count` shells: its rows and a pad at each end, less
/// the room under the header.
pub fn panelListMax(height: f64, count: usize) f64 {
    const content = 2 * look.z(look.space.xs) + @as(f64, @floatFromInt(count)) * look.z(look.panel.row_h);
    return @max(0, content - (height - look.z(look.panel.header_h)));
}

/// The close mark at the right end of a row.
pub fn panelRowClose(row_x: f64, row_w: f64) f64 {
    return row_x + row_w - look.z(look.panel.button);
}

/// The shell row under a point in the list at the right of the panel, or null (`count` shells; none under two).
pub fn panelRowAt(width: f64, x: f64, y: f64, count: usize, scroll: f64) ?usize {
    if (count < 2 or x < width - look.z(look.panel.list_w)) return null;
    // The list scrolls under the header, so the pad above the first row scrolls away too.
    if (y < look.z(look.panel.header_h)) return null;
    const rel = y - look.z(look.panel.header_h) - look.z(look.space.xs) + scroll;
    if (rel < 0) return null;
    const row: usize = @intFromFloat(@floor(rel / look.z(look.panel.row_h)));
    return if (row < count) row else null;
}

test "panel header: buttons from the right edge, title shrinks before the buttons" {
    const w: f64 = 600;
    const h = panelHeader(w, 50, 100, 0, false);
    try std.testing.expectEqual(@as(f64, 600 - 8 - 28), h.trash_x);
    try std.testing.expectEqual(@as(f64, 600 - 8 - 28 - 8 - 1), h.rule_x);
    try std.testing.expectEqual(@as(f64, 8), h.label_x);
    try std.testing.expectEqual(@as(f64, 8 + 50 + 8), h.title_x);
    try std.testing.expectEqual(@as(f64, 100), h.title_w);
    try std.testing.expectEqual(PanelButton.delete, panelButtonAt(h, false, h.trash_x + 3, 10).?);
    try std.testing.expectEqual(PanelButton.close, panelButtonAt(h, false, h.hide_x + 3, 10).?);
    try std.testing.expectEqual(PanelButton.new, panelButtonAt(h, false, h.plus_x + 3, 10).?);
    try std.testing.expectEqual(PanelButton.rename, panelButtonAt(h, false, h.pencil_x + 3, 10).?);
    try std.testing.expect(panelButtonAt(h, true, h.pencil_x + 3, 10) == null); // no pencil while the field is open
    try std.testing.expect(panelButtonAt(h, false, h.trash_x + 3, 40) == null); // below the header
    // A long title gives way.
    const narrow = panelHeader(300, 50, 1000, 0, false);
    try std.testing.expect(narrow.title_w < 1000);
    try std.testing.expect(narrow.pencil_x + 28 <= narrow.plus_x);
    // The name field is at most two list widths.
    try std.testing.expectEqual(@as(f64, 300), panelHeader(1200, 50, 100, 0, true).title_w);
}

test "panel list rows by arithmetic, and none under two shells" {
    const w: f64 = 600;
    const lx = w - look.z(look.panel.list_w) + 10;
    const top = look.z(look.panel.header_h) + look.z(look.space.xs);
    try std.testing.expectEqual(@as(?usize, 0), panelRowAt(w, lx, top + 3, 3, 0));
    try std.testing.expectEqual(@as(?usize, 2), panelRowAt(w, lx, top + 2 * look.z(look.panel.row_h) + 3, 3, 0));
    try std.testing.expect(panelRowAt(w, lx, top + 3 * look.z(look.panel.row_h) + 3, 3, 0) == null);
    try std.testing.expect(panelRowAt(w, 10, top + 3, 3, 0) == null); // in the terminal area
    try std.testing.expect(panelRowAt(w, lx, top + 3, 1, 0) == null); // one shell: no list
    // Scrolled by one row, the first row is above the header and the row under the pointer is the next one.
    try std.testing.expectEqual(@as(?usize, 1), panelRowAt(w, lx, top + 3, 3, look.z(look.panel.row_h)));
    try std.testing.expect(panelRowAt(w, lx, look.z(look.panel.header_h) - 2, 3, 0) == null);
    // Four rows in a panel with room for two: the list scrolls by the rest.
    const room = look.z(look.panel.header_h) + 2 * look.z(look.panel.row_h);
    try std.testing.expectEqual(@as(f64, 2 * look.z(look.space.xs) + 2 * look.z(look.panel.row_h)), panelListMax(room, 4));
    try std.testing.expectEqual(@as(f64, 0), panelListMax(1000, 4));
    try std.testing.expectEqual(@as(f64, 0), panelListWidth(1));
    const t = panelTerm(600, 240, 1);
    try std.testing.expectEqual(@as(f64, 16), t.x);
    try std.testing.expectEqual(@as(f64, 600 - 32), t.w);
    try std.testing.expectEqual(@as(f64, 240 - 32 - 6 - 4), t.h);
}
