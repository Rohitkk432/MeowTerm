//! Sidebar arithmetic: which row a pointer is over and which part of it. All in the view's own
//! top-down coordinates, with no stored frames. A group header is 24 high and a tab 30,
//! with 4 between rows, all at the current zoom (`look.z`).
const std = @import("std");

const look = @import("look.zig");
const ws = @import("../model/workspace.zig");

pub const drag_threshold = look.sidebar.drag_threshold;
pub const dwell_ms = look.timing.dwell_ms;

pub fn stripH() f64 {
    return look.z(look.sidebar.strip_h);
}

pub fn rowGap() f64 {
    return look.z(look.sidebar.row_gap);
}

/// Tabs whose row has two lines (an agent with a detail line). The sidebar of the window being
/// drawn or hit-tested sets it first, because tab ids are only unique inside one window.
pub const max_tall = 256;
var tall_buf: [max_tall]ws.Id = undefined;
var tall_len: usize = 0;

pub fn setTall(ids: []const ws.Id) void {
    tall_len = @min(ids.len, max_tall);
    @memcpy(tall_buf[0..tall_len], ids[0..tall_len]);
}

fn isTall(id: ws.Id) bool {
    return std.mem.indexOfScalar(ws.Id, tall_buf[0..tall_len], id) != null;
}

// Project headings: a caption above the first tab of a run that shares a git repository. The sidebar names those tabs before it
// draws or hit-tests (as `setTall` does); a heading adds `heading_h` above its row and belongs to no row.
var head_buf: [max_tall]ws.Id = undefined;
var head_len: usize = 0;

pub fn setHeadings(ids: []const ws.Id) void {
    head_len = @min(ids.len, max_tall);
    @memcpy(head_buf[0..head_len], ids[0..head_len]);
}

pub fn headingH(rows: []const ws.Row, i: usize) f64 {
    if (head_len == 0 or i >= rows.len or rows[i] != .tab) return 0;
    return if (std.mem.indexOfScalar(ws.Id, head_buf[0..head_len], rows[i].tab) != null) look.z(look.sidebar.heading_h) else 0;
}

/// R1: every tab row has the calm two-line height. The sidebar of the window being drawn sets it, as it sets `setTall`.
var calm: bool = false;

pub fn setCalm(on: bool) void {
    calm = on;
}

pub fn rowHeight(rows: []const ws.Row, i: usize) f64 {
    if (i >= rows.len) return look.z(look.sidebar.row_h);
    return look.z(switch (rows[i]) {
        .header => look.sidebar.header_h,
        .tab => |id| if (calm) look.sidebar.calm_row_h else if (isTall(id)) look.sidebar.agent_row_h else look.sidebar.row_h,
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
    var y = stripH();
    for (0..@min(row, rows.len)) |k| y += pitch(rows, k);
    return y + headingH(rows, row) - scroll;
}

/// The row under `y` and the part of it. A pointer below the last row gives `row == rows.len`.
pub fn targetAt(y: f64, scroll: f64, rows: []const ws.Row) Target {
    const rel = y - stripH() + scroll;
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
    if (y < stripH()) return null;
    const t = targetAt(y, scroll, rows);
    if (t.row >= rows.len) return null;
    const top = rowTop(rows, t.row, scroll);
    return if (y >= top and y < top + rowHeight(rows, t.row)) t.row else null;
}

pub fn dragStarted(dx: f64, dy: f64) bool {
    return dx * dx + dy * dy >= drag_threshold * drag_threshold;
}

pub fn maxScroll(rows: []const ws.Row, view_h: f64) f64 {
    return @max(0, rowTop(rows, rows.len, 0) - view_h);
}

/// The close mark's hit rectangle in a row `w` wide: 24 wide, centred 15 from the right edge.
pub fn closeHitX(w: f64, x: f64) bool {
    const c = w - look.z(look.sidebar.list_pad) - look.z(look.sidebar.close_from_right);
    return @abs(x - c) <= look.z(look.sidebar.close_hit) / 2;
}

pub const Part = enum { none, strip, plus, body, close };
pub const Hit = struct { row: usize = 0, part: Part = .none };

/// Left edge of the collapse button in the sidebar's top bar. Collapsed, it is centred in the 52 wide bar.
pub fn stripButtonX(width: f64, collapsed: bool) f64 {
    const b = look.z(look.sidebar.strip_button);
    return if (collapsed) (width - b) / 2 else look.z(look.sidebar.list_pad);
}

/// Left edge of the + (new tab) button in the sidebar's top bar: the trailing end. A collapsed bar has none.
pub fn plusButtonX(width: f64) f64 {
    return width - look.z(look.sidebar.list_pad) - look.z(look.sidebar.strip_button);
}

/// What is under a point of the sidebar: the collapse button, the + button, a row, a row's close mark, or nothing.
/// A collapsed sidebar has no close marks.
pub fn hit(rows: []const ws.Row, width: f64, collapsed: bool, x: f64, y: f64, scroll: f64) Hit {
    if (y < stripH()) {
        const b = look.z(look.sidebar.strip_button);
        const bx = stripButtonX(width, collapsed);
        const by = look.z(look.sidebar.strip_top);
        if (x >= bx and x < bx + b and y >= by and y < by + b) return .{ .part = .strip };
        const px = plusButtonX(width);
        if (!collapsed and x >= px and x < px + b and y >= by and y < by + b) return .{ .part = .plus };
        return .{};
    }
    const row = rowAt(y, scroll, rows) orelse return .{};
    if (!collapsed and closeHitX(width, x)) return .{ .row = row, .part = .close };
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

// The title row (M1): 40 points across the window with `plus` and the cog at the trailing end.

pub fn titleRowH() f64 {
    return look.z(look.title_row.h);
}

pub const TitleButton = enum { new_tab, settings, history, awake, waiting, bell, chip0, chip1, chip2, phone, more };

/// T1: settings, the bell and the account chips live behind one "..." button left of Stay Awake. Set by `titlerow.sync`.
var calm_title = false;

pub fn setCalmTitle(on: bool) void {
    calm_title = on;
}

fn moreW() f64 {
    return if (calm_title) look.z(look.title_row.button) else 0;
}

/// Where the horizontal tab strip begins: after the traffic lights.
pub fn rowInsetX() f64 {
    return look.z(if (full_screen) look.title_row.lights_inset_full else look.title_row.lights_inset);
}

/// The window being drawn or hit-tested is in full screen: no traffic lights, so the row starts 10 in, not 82.
/// Set by the title row and the tab strip before they use the row's arithmetic, as `setTall` is for the sidebar.
var full_screen = false;

pub fn setFullScreen(on: bool) void {
    full_screen = on;
}

pub fn stripX0() f64 {
    return rowInsetX();
}

/// What the title row's layout depends on besides its width: how wide the tab strip is (with the active tab's
/// name before it and `»N` after), and how wide the folder name is. Set by `titlerow.sync` before the row is
/// drawn or hit, as `setFullScreen` is.
var strip_span: f64 = 0;
var label_w: f64 = 0;
/// Widths of the Stay Awake and History buttons while they carry a text label (0: the plain square), and of the
/// "waiting" chip left of Stay Awake (0: not shown). Set by `titlerow.sync`.
var awake_w: f64 = 0;
var history_w: f64 = 0;
var chip_w: f64 = 0;
/// Width of the bell (the notifications centre) left of the chip, 0 while the setting keeps no history.
var bell_w: f64 = 0;
/// How many agent account chips sit left of the cog (one per agent that is switched on).
var chip_n: usize = 0;

pub fn setAccountChips(n: usize) void {
    chip_n = @min(n, 3);
}

/// The phone remote's chip (a square like the account chips, always the last one before the cog); set by `titlerow.sync`.
var phone_on = false;

pub fn setPhoneChip(on: bool) void {
    phone_on = on;
}

/// Room the account chips and the phone chip take left of the cog, with the gap before each.
fn chipsTotal() f64 {
    return @as(f64, @floatFromInt(chip_n + @intFromBool(phone_on))) * (look.z(look.title_row.button) + look.z(look.space.xs));
}

pub fn setBell(on: bool) void {
    bell_w = if (on) look.z(look.title_row.button) else 0;
}

pub fn setTitleLabels(awake: f64, history: f64, chip: f64) void {
    awake_w = awake;
    history_w = history;
    chip_w = chip;
}

/// Width of a title-row button: the square, or wider when it has a label or is the count chip.
pub fn titleButtonW(b: TitleButton) f64 {
    const size = look.z(look.title_row.button);
    return switch (b) {
        .awake => if (awake_w > 0) awake_w else size,
        .history => if (history_w > 0) history_w else size,
        .waiting => chip_w,
        .bell => if (calm_title) 0 else bell_w,
        .chip0 => if (chip_n > 0 and !calm_title) size else 0,
        .chip1 => if (chip_n > 1 and !calm_title) size else 0,
        .chip2 => if (chip_n > 2 and !calm_title) size else 0,
        .phone => if (phone_on and !calm_title) size else 0,
        .settings => if (calm_title) 0 else size,
        .more => moreW(),
        else => size,
    };
}

pub fn setTitleLayout(span: f64, label: f64) void {
    strip_span = span;
    label_w = label;
}

/// The row as the reference design's `TabBar` lays it out (WorkspaceView.swift:384-440), left to right, 4 apart: the
/// strip, `+`, a spacer, Settings, the folder name, Stay Awake, History. Left edge of a title-row button in a
/// row `width` wide.
pub fn titleButtonX(width: f64, b: TitleButton) f64 {
    const size = look.z(look.title_row.button);
    const gap = look.z(look.space.xs);
    const history = width - look.z(look.title_row.pad) - titleButtonW(.history);
    const awake = history - gap - titleButtonW(.awake);
    const more = awake - gap - moreW();
    const chip = (if (calm_title) more else awake) - gap - chip_w;
    const bell = (if (chip_w > 0) chip else awake) - gap - bell_w;
    return switch (b) {
        .more => more,
        .history => history,
        .awake => awake,
        .waiting => chip,
        .bell => bell,
        .settings => (if (bell_w > 0) bell else if (chip_w > 0) chip else awake) - gap - (if (label_w > 0) label_w + gap else 0) - size,
        // The account chips sit just left of the cog.
        .chip0 => titleButtonX(width, .settings) - chipsTotal(),
        .chip1 => titleButtonX(width, .chip0) + size + gap,
        .chip2 => titleButtonX(width, .chip0) + 2 * (size + gap),
        .phone => titleButtonX(width, .settings) - gap - size,
        .new_tab => stripX0() + (if (strip_span > 0) strip_span + gap else 0),
    };
}

/// Where the strip's room ends: left of the plus, the spacer (at least `Space.xl`) and the cog.
pub fn stripRoomEnd(width: f64) f64 {
    const size = look.z(look.title_row.button);
    const gap = look.z(look.space.xs);
    const settings_bare = titleButtonX(width, .awake) - (if (calm_title) moreW() + gap else 0) - (if (chip_w > 0) chip_w + gap else 0) - (if (bell_w > 0) bell_w + gap else 0) - gap - size;
    return settings_bare - look.z(look.space.xl) - size - gap - chipsTotal();
}

/// The folder name's room: from past the cog to Stay Awake, and the left edge it can use at the least.
pub fn labelRoom(width: f64) struct { left: f64, right: f64 } {
    const size = look.z(look.title_row.button);
    const gap = look.z(look.space.xs);
    const plus_end = stripX0() + (if (strip_span > 0) strip_span + gap else 0) + size;
    return .{
        .left = plus_end + look.z(look.space.xl) + size + gap + chipsTotal(),
        .right = (if (bell_w > 0) titleButtonX(width, .bell) else if (chip_w > 0) titleButtonX(width, .waiting) else titleButtonX(width, .awake)) - gap,
    };
}

/// The sidebar's top bar has its own + while it is wide, so the title row's is not drawn or hit.
var plus_in_sidebar = false;

pub fn setPlusInSidebar(on: bool) void {
    plus_in_sidebar = on;
}

pub fn titleButtonAt(width: f64, x: f64, y: f64) ?TitleButton {
    const size = look.z(look.title_row.button);
    const top = (titleRowH() - size) / 2;
    if (y < top or y >= top + size) return null;
    inline for (.{ TitleButton.new_tab, TitleButton.settings, TitleButton.history, TitleButton.awake, TitleButton.waiting, TitleButton.bell, TitleButton.chip0, TitleButton.chip1, TitleButton.chip2, TitleButton.phone, TitleButton.more }) |b| {
        const bx = titleButtonX(width, b);
        const bw = titleButtonW(b);
        if (bw > 0 and x >= bx and x < bx + bw and !(b == .new_tab and plus_in_sidebar)) return b;
    }
    return null;
}

const t_rows = [_]ws.Row{ .{ .header = 1 }, .{ .tab = 2 }, .{ .tab = 3 } };

test "T1: with the calm title only history, awake and the more button remain" {
    defer setCalmTitle(false);
    setCalmTitle(true);
    try std.testing.expectEqual(@as(f64, 0), titleButtonW(.settings));
    try std.testing.expectEqual(@as(f64, 0), titleButtonW(.bell));
    setAccountChips(3);
    defer setAccountChips(0);
    try std.testing.expectEqual(@as(f64, 0), titleButtonW(.chip0));
    try std.testing.expectEqual(@as(f64, 0), titleButtonW(.chip2));
    try std.testing.expect(titleButtonW(.more) > 0);
    const more = titleButtonX(900, .more);
    try std.testing.expectEqual(titleButtonX(900, .awake) - 4 - titleButtonW(.more), more);
    try std.testing.expectEqual(TitleButton.more, titleButtonAt(900, more + 3, 20).?);
}

test "the phone chip sits just left of the cog, after the account chips, and no chip overlaps another" {
    defer setPhoneChip(false);
    defer setAccountChips(0);
    setAccountChips(2);
    setPhoneChip(true);
    const size = look.z(look.title_row.button);
    const gap = look.z(look.space.xs);
    const settings = titleButtonX(900, .settings);
    try std.testing.expectEqual(settings - gap - size, titleButtonX(900, .phone));
    try std.testing.expectEqual(titleButtonX(900, .chip1) + size + gap, titleButtonX(900, .phone));
    // Left to right: chip0, chip1, phone, settings, with a gap and no overlap.
    try std.testing.expect(titleButtonX(900, .chip0) + size <= titleButtonX(900, .chip1));
    try std.testing.expect(titleButtonX(900, .chip1) + size <= titleButtonX(900, .phone));
    try std.testing.expect(titleButtonX(900, .phone) + size <= settings);
    try std.testing.expectEqual(TitleButton.phone, titleButtonAt(900, titleButtonX(900, .phone) + 3, 20).?);
    // The free room for the folder name ends left of the leftmost chip, so the phone chip adds its width to the cluster.
    const room_with = stripRoomEnd(900);
    setPhoneChip(false);
    try std.testing.expectEqual(room_with + size + gap, stripRoomEnd(900));
    // The calm title hides it, like the account chips.
    setPhoneChip(true);
    setCalmTitle(true);
    defer setCalmTitle(false);
    try std.testing.expectEqual(@as(f64, 0), titleButtonW(.phone));
}

test "an agent row is taller and moves the rows below it" {
    defer setTall(&.{});
    setTall(&.{2});
    try std.testing.expectEqual(@as(f64, 57), pitch(&t_rows, 1));
    try std.testing.expectEqual(@as(f64, 35), pitch(&t_rows, 2));
    try std.testing.expectEqual(@as(f64, 32 + 27 + 57), rowTop(&t_rows, 2, 0));
    // The tall row is 54 high: a point 50 down is still its body.
    try std.testing.expectEqual(@as(?usize, 1), rowAt(32 + 27 + 50, 0, &t_rows));
    setTall(&.{});
    try std.testing.expectEqual(@as(f64, 35), pitch(&t_rows, 1));
}

test "row pitch is 35 for a tab and 27 for a header" {
    defer look.scale = 1;
    try std.testing.expectEqual(@as(f64, 35), pitch(&t_rows, 1));
    try std.testing.expectEqual(@as(f64, 27), pitch(&t_rows, 0));
    try std.testing.expectEqual(@as(f64, 32), rowTop(&t_rows, 0, 0));
    try std.testing.expectEqual(@as(f64, 59), rowTop(&t_rows, 1, 0));
    try std.testing.expectEqual(@as(f64, 94), rowTop(&t_rows, 2, 0));
    try std.testing.expectEqual(@as(f64, 129), rowTop(&t_rows, 3, 0));
    look.scale = 2;
    try std.testing.expectEqual(@as(f64, 54), pitch(&t_rows, 0));
    try std.testing.expectEqual(@as(f64, 64), stripH());
}

test "row and zone come from arithmetic, with a scrolled list" {
    const rows = [_]ws.Row{ .{ .tab = 1 }, .{ .tab = 2 }, .{ .tab = 3 }, .{ .tab = 4 }, .{ .tab = 5 } };
    const top = stripH();
    var t = targetAt(top + 2, 0, &rows);
    try std.testing.expectEqual(Target{ .row = 0, .zone = .before }, t);
    t = targetAt(top + 35 + 15, 0, &rows);
    try std.testing.expectEqual(Target{ .row = 1, .zone = .onto }, t);
    t = targetAt(top + 2 * 35 - 3, 0, &rows);
    try std.testing.expectEqual(Target{ .row = 1, .zone = .after }, t);
    // Scrolled by two and a half pitches, the same pointer lands on a later row.
    t = targetAt(top + 30, 2.5 * 35, &rows);
    try std.testing.expectEqual(Target{ .row = 3, .zone = .onto }, t);
    t = targetAt(top + 5 * 35 + 10, 0, &rows);
    try std.testing.expectEqual(Target{ .row = 5, .zone = .before }, t);
    try std.testing.expect(rowAt(10, 0, &rows) == null);
    // Inside the 3 point gap under row 0 no row is hit; inside the row one is.
    try std.testing.expect(rowAt(top + 33, 0, &rows) == null);
    try std.testing.expectEqual(@as(?usize, 0), rowAt(top + 29, 0, &rows));
}

test "a header row is shorter than a tab row in hit testing" {
    // Header occupies 32..56, gap to 59, the tab starts at 59.
    try std.testing.expectEqual(@as(?usize, 0), rowAt(55, 0, &t_rows));
    try std.testing.expect(rowAt(58, 0, &t_rows) == null);
    try std.testing.expectEqual(@as(?usize, 1), rowAt(61, 0, &t_rows));
}

test "close mark hit area is 24 wide, 15 from the right edge of the row" {
    // Row 220 wide: the row ends at 212 (8 inset), the mark centre is at 197.
    try std.testing.expect(closeHitX(220, 197));
    try std.testing.expect(closeHitX(220, 186));
    try std.testing.expect(!closeHitX(220, 184));
    try std.testing.expect(!closeHitX(220, 212));
}

test "scroll limit is the end of the list minus the view" {
    try std.testing.expectEqual(@as(f64, 0), maxScroll(&t_rows, 500));
    try std.testing.expectEqual(@as(f64, 29), maxScroll(&t_rows, 100));
}

test "drag starts at 4 points" {
    try std.testing.expect(!dragStarted(3, 0));
    try std.testing.expect(!dragStarted(2, 2));
    try std.testing.expect(dragStarted(0, 4));
    try std.testing.expect(dragStarted(3, 3));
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

test "hit: collapse button, row body and close mark" {
    const w: f64 = 220;
    try std.testing.expectEqual(Part.strip, hit(&t_rows, w, false, 10, 10, 0).part);
    try std.testing.expectEqual(Part.none, hit(&t_rows, w, false, 100, 10, 0).part);
    try std.testing.expectEqual(Part.plus, hit(&t_rows, w, false, 190, 10, 0).part);
    try std.testing.expectEqual(Part.none, hit(&t_rows, 52, true, 46, 10, 0).part);
    // The first tab row is the second row (index 1), at y 60 to 90.
    const body = hit(&t_rows, w, false, 50, 70, 0);
    try std.testing.expectEqual(@as(usize, 1), body.row);
    try std.testing.expectEqual(Part.body, body.part);
    try std.testing.expectEqual(Part.close, hit(&t_rows, w, false, 199, 70, 0).part);
    // A collapsed bar has no close mark and centres its button.
    try std.testing.expectEqual(Part.body, hit(&t_rows, 52, true, 40, 70, 0).part);
    try std.testing.expectEqual(@as(f64, 11), stripButtonX(52, true));
    try std.testing.expectEqual(Part.strip, hit(&t_rows, 52, true, 20, 10, 0).part);
}

test "labelled buttons and the waiting chip push the row's buttons left" {
    defer setTitleLabels(0, 0, 0);
    defer setTitleLayout(0, 0);
    setTitleLayout(0, 0);
    setTitleLabels(70, 80, 60);
    // History is 80 wide at the end (892 - 80), Stay Awake 70 before it, the chip 60 before that, 4 apart.
    try std.testing.expectEqual(@as(f64, 812), titleButtonX(900, .history));
    try std.testing.expectEqual(@as(f64, 738), titleButtonX(900, .awake));
    try std.testing.expectEqual(@as(f64, 674), titleButtonX(900, .waiting));
    try std.testing.expectEqual(TitleButton.waiting, titleButtonAt(900, 700, 20).?);
    try std.testing.expectEqual(TitleButton.awake, titleButtonAt(900, 800, 20).?);
    // The folder name's room ends before the chip.
    try std.testing.expectEqual(@as(f64, 670), labelRoom(900).right);
    // No chip: its place answers nothing.
    setTitleLabels(70, 80, 0);
    try std.testing.expect(titleButtonAt(900, 700, 20) == null);
}

test "the bell sits left of the chip and pushes the cog and the folder name left" {
    defer setBell(false);
    defer setTitleLabels(0, 0, 0);
    defer setTitleLayout(0, 0);
    setTitleLayout(0, 0);
    setTitleLabels(0, 0, 0);
    setBell(true);
    // Stay Awake 828 to 858 as before; the bell is 30 wide, 4 before it.
    try std.testing.expectEqual(@as(f64, 794), titleButtonX(900, .bell));
    try std.testing.expectEqual(TitleButton.bell, titleButtonAt(900, 800, 20).?);
    try std.testing.expectEqual(@as(f64, 794 - 4 - 30), titleButtonX(900, .settings));
    try std.testing.expectEqual(@as(f64, 790), labelRoom(900).right);
    // With a chip the bell moves left of it.
    setTitleLabels(0, 0, 60);
    try std.testing.expectEqual(@as(f64, 828 - 4 - 60 - 4 - 30), titleButtonX(900, .bell));
    // Off: nothing answers at its place.
    setBell(false);
    setTitleLabels(0, 0, 0);
    try std.testing.expectEqual(TitleButton.settings, titleButtonAt(900, 800, 20).?);
}

test "title row buttons are in order: strip, plus, cog, name, cup, clock" {
    defer look.scale = 1;
    defer setTitleLayout(0, 0);
    setTitleLayout(0, 0);
    try std.testing.expectEqual(@as(f64, 40), titleRowH());
    // 900 wide: buttons are the reference design's tab height (30), the row pads 8 at the end: the clock spans 862 to 892, the
    // cup 828 to 858 (4 apart), the cog 794 to 824 while there is no folder name.
    try std.testing.expectEqual(@as(f64, 862), titleButtonX(900, .history));
    try std.testing.expectEqual(@as(f64, 828), titleButtonX(900, .awake));
    try std.testing.expectEqual(@as(f64, 794), titleButtonX(900, .settings));
    try std.testing.expectEqual(TitleButton.history, titleButtonAt(900, 870, 20).?);
    try std.testing.expectEqual(TitleButton.awake, titleButtonAt(900, 840, 20).?);
    try std.testing.expectEqual(TitleButton.settings, titleButtonAt(900, 800, 20).?);
    try std.testing.expect(titleButtonAt(900, 859, 20) == null);
    try std.testing.expect(titleButtonAt(900, 870, 3) == null);
    // The strip starts after the traffic lights; with no strip the plus comes right after them.
    try std.testing.expectEqual(@as(f64, 82), stripX0());
    try std.testing.expectEqual(@as(f64, 82), titleButtonX(900, .new_tab));
    try std.testing.expectEqual(TitleButton.new_tab, titleButtonAt(900, 90, 20).?);
    // A strip 300 wide: the plus follows it, 4 after.
    setTitleLayout(300, 0);
    try std.testing.expectEqual(@as(f64, 82 + 304), titleButtonX(900, .new_tab));
    // The folder name (60 wide) sits between the cog and the cup, 4 each side.
    setTitleLayout(300, 60);
    try std.testing.expectEqual(@as(f64, 828 - 4 - 60 - 4 - 30), titleButtonX(900, .settings));
    const room = labelRoom(900);
    try std.testing.expectEqual(@as(f64, 82 + 304 + 30 + 12 + 30 + 4), room.left);
    try std.testing.expectEqual(@as(f64, 824), room.right);
    // The strip may run to the plus, a spacer of 12 and the cog without a name.
    try std.testing.expectEqual(@as(f64, 794 - 12 - 30 - 4), stripRoomEnd(900));
    // Full screen hides the traffic lights: the row starts 10 in.
    setTitleLayout(0, 0);
    setFullScreen(true);
    try std.testing.expectEqual(@as(f64, 10), stripX0());
    setFullScreen(false);
    look.scale = 1.5;
    try std.testing.expectEqual(@as(f64, 60), titleRowH());
    try std.testing.expectEqual(@as(f64, 900 - 12 - 45), titleButtonX(900, .history));
}

test "R1: a calm row has the calm height, whatever the agent state" {
    defer setCalm(false);
    defer setTall(&.{});
    setTall(&.{2});
    setCalm(true);
    try std.testing.expectEqual(look.z(look.sidebar.calm_row_h), rowHeight(&t_rows, 1));
    try std.testing.expectEqual(look.z(look.sidebar.calm_row_h), rowHeight(&t_rows, 2));
    setCalm(false);
    try std.testing.expectEqual(look.z(look.sidebar.agent_row_h), rowHeight(&t_rows, 1));
    try std.testing.expectEqual(look.z(look.sidebar.row_h), rowHeight(&t_rows, 2));
}
