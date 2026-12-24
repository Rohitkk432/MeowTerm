//! One tab, drawn. The sidebar rows, the icon rail, the top strip and the preview pictures of Settings > Customizability all come
//! from here, so a look chosen in Settings is the look of the window. The caller supplies the facts and the box; nothing here
//! reads the workspace. Sizes come from `look.tab` times `scale`, so a preview can be drawn smaller than the window.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const config = @import("../app/config.zig");
const calmrow = @import("../model/calmrow.zig");
const draw = @import("draw.zig");
const look = @import("look.zig");
const theme = @import("theme.zig");
const tiles = @import("tiles.zig");
const T = look.tab;

/// The five choices of Settings > Customizability that a tab depends on.
pub const Looks = struct {
    rows: config.SidebarRows = .two_lines,
    state: config.TabState = .shape,
    needs: config.TabNeeds = .tint,
    open: config.TabOpen = .pill,

    pub fn of(c: *const config.Config) Looks {
        return .{ .rows = c.sidebar_rows, .state = c.tab_state, .needs = c.tab_needs, .open = c.tab_open };
    }
};

pub const Tile = union(enum) {
    agent: tiles.Kind,
    shell,
    /// An SF Symbol of a program with its own colour, or of a file or a board.
    program: [:0]const u8,
    symbol: [:0]const u8,
    /// The user's own icon: an emoji.
    emoji: []const u8,
};

pub const Tab = struct {
    title: []const u8,
    /// Second line of a two-line row, after the state: "api-gateway · muted".
    rest: []const u8 = "",
    tile: Tile = .shell,
    /// The tab's number on the shell tile, 0 for the prompt symbol.
    number: u8 = 0,
    word: calmrow.Word = .none,
    /// Seconds in the state, or since the last activity.
    age: ?i64 = null,
    open: bool = false,
    hover: bool = false,
    focused: bool = false,
    pinned: bool = false,
    dirty: bool = false,
    /// The tab is being renamed: no title is drawn, the field covers it.
    renaming: bool = false,
    face: ?draw.Face = null,
    /// The user's own title colour.
    tint: ?theme.Color = null,
    /// The colour of the group the tab is in.
    group: ?theme.Color = null,
};

pub fn markOf(w: calmrow.Word) ?draw.Mark {
    return switch (w) {
        .none => null,
        .working => .working,
        .needs_you => .needs_you,
        .done => .done,
    };
}

/// Where the mark goes. With "at the end" a tab that has no room there keeps the shape on its tile.
pub fn markPlace(state: config.TabState, no_room: bool) enum { tile_shape, tile_dot, end } {
    return switch (state) {
        .shape => .tile_shape,
        .dot => .tile_dot,
        .end => if (no_room) .tile_shape else .end,
    };
}

/// The fill of a tab's box, which is also what a mark on the tile is cut out of. `none` means the window's ground shows.
pub fn ground(t: Tab, l: Looks, is_top: bool, p: theme.Palette) struct { c: theme.Color, none: bool } {
    if (t.open) {
        if (is_top and l.open == .underline) return .{ .c = p.sidebar, .none = true };
        if (is_top and l.open == .joined) return .{ .c = p.background, .none = false };
        return .{ .c = p.surface_raised, .none = false };
    }
    if (t.hover) return .{ .c = p.surface_hover, .none = false };
    if (t.word == .needs_you and l.needs == .tint) return .{ .c = p.sidebar.mix(T.needs_tint, p.warning), .none = false };
    return .{ .c = p.sidebar, .none = true };
}

/// The tile centred on (cx, cy) with the state on its corner.
pub fn tile(t: Tab, l: Looks, cx: f64, cy: f64, size: f64, no_room: bool, on: theme.Color, p: theme.Palette, scale: f64, turn: f64) void {
    switch (t.tile) {
        .agent => |k| tiles.agent(k, cx, cy, size, true),
        .shell => tiles.shell(cx, cy, size, t.number),
        .program => |s| tiles.program(s, cx, cy, size, p),
        .symbol => |s| tiles.symbol(s, cx, cy, size, p),
        .emoji => |e| {
            draw.fillRound(.{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size }, size * 0.27, p.surface_raised, 1);
            const fs = size * 0.54;
            const w = draw.textWidth(e, fs, .regular);
            draw.textMid(e, cx - w / 2, cy, w + 4, fs, p.text, .regular);
        },
    }
    const m = markOf(t.word) orelse return;
    const big = size >= T.tile * scale;
    const d = (if (big) T.badge else T.badge_small) * scale;
    const x = cx + size / 2 - 2 * scale;
    const y = cy - size / 2 + 2 * scale;
    switch (markPlace(l.state, no_room)) {
        .tile_shape => draw.stateMark(m, x, y, d, T.badge_ring * scale, p, on, turn),
        .tile_dot => {
            draw.fillDot(x, y, (T.dot + 2 * T.badge_ring) * scale, on);
            draw.fillDot(x, y, T.dot * scale, markColor(m, p));
        },
        .end => {},
    }
}

pub fn markColor(m: draw.Mark, p: theme.Palette) theme.Color {
    return switch (m) {
        .working => p.working,
        .needs_you => p.warning,
        .done => p.success,
    };
}

fn box(r: u.Rect, radius: f64, t: Tab, l: Looks, is_top: bool, p: theme.Palette) theme.Color {
    const g = ground(t, l, is_top, p);
    if (!g.none) draw.fillRound(r, radius, g.c, 1);
    if (t.open and !(is_top and l.open != .pill)) draw.strokeRound(r, radius, p.text, look.alpha.border, look.stroke.hairline);
    if (t.focused) draw.focusRing(.{ .x = r.x + 2, .y = r.y + 2, .w = r.w - 4, .h = r.h - 4 }, radius - 2, p);
    return g.c;
}

fn closeAt(cx: f64, cy: f64, p: theme.Palette, scale: f64) void {
    draw.symbolAt("xmark", cx, cy, look.font.glyph_close * scale, look.weight.bold, p.secondary, 1);
}

/// The centre of the close mark, from the right edge of the tab. The hit box is `look.sidebar.close_hit` square around it.
pub const close_from_right: f64 = 16;

/// A sidebar row in box `r`: two lines, one line, or the bare tile of the icon rail.
pub fn row(t: Tab, l: Looks, r: u.Rect, p: theme.Palette, scale: f64, turn: f64) void {
    const cy = r.y + r.h / 2;
    const on = box(r, (look.corner + 2) * scale, t, l, false, p);
    if (t.word == .needs_you and l.needs == .edge) {
        draw.fillRound(.{ .x = r.x, .y = r.y + r.h * 0.22, .w = T.edge_w * scale, .h = r.h * 0.56 }, T.edge_w * scale / 2, p.warning, 1);
    }
    if (l.rows == .icons) return tile(t, l, r.x + r.w / 2, cy, T.tile * scale, true, on, p, scale, turn);
    const one = l.rows == .one_line;
    const size = (if (one) T.tile_small else T.tile) * scale;
    const pad = (if (one) @as(f64, 6) else 8) * scale;
    tile(t, l, r.x + pad + size / 2, cy, size, t.renaming, on, p, scale, turn);
    if (t.renaming) return;
    const x = r.x + pad + size + (if (one) @as(f64, 9) else 10) * scale;
    var right = r.x + r.w - pad;
    if (t.hover) {
        closeAt(r.x + r.w - close_from_right * scale, cy, p, scale);
        right = r.x + r.w - (close_from_right + 12) * scale;
    } else {
        if (one) {
            var ab: [16]u8 = undefined;
            const age = calmrow.shortText(&ab, t.word, t.age);
            if (age.len > 0) {
                const need = t.word == .needs_you;
                const face: draw.Face = if (need) .semibold else .regular;
                const w = draw.textWidth(age, look.font.caption * scale, face);
                draw.textMid(age, right - w, cy, w + 2, look.font.caption * scale, if (need) p.warning else p.tertiary, face);
                right -= w + 8 * scale;
            }
        }
        if (t.pinned or t.dirty) {
            if (t.dirty) draw.fillDot(right - 5 * scale, cy, look.sidebar.tab_dirty * scale, p.secondary) else draw.symbolAt("pin.fill", right - 5 * scale, cy, look.font.glyph_close * scale, look.weight.regular, p.tertiary, 1);
            right -= 16 * scale;
        }
        if (markPlace(l.state, false) == .end) if (markOf(t.word)) |m| {
            draw.stateMark(m, right - T.end_mark * scale / 2, cy, T.end_mark * scale, 0, p, on, turn);
            right -= (T.end_mark + 6) * scale;
        };
    }
    const face: draw.Face = t.face orelse if (t.open) .rounded_semibold else .rounded;
    const col = t.tint orelse p.text;
    const w = @max(0, right - x);
    if (one) return draw.textMid(t.title, x, cy, w, look.font.body * scale, col, face);
    draw.textMid(t.title, x, r.y + r.h * 0.33, w, look.font.body * scale, col, face);
    // The state is drawn at its full width first; the folder gets what is left.
    var sb: [48]u8 = undefined;
    const st = calmrow.stateText(&sb, t.word, t.age);
    const y2 = r.y + r.h * 0.70;
    const fs = look.font.label * scale;
    var x2 = x;
    if (st.len > 0) {
        const need = t.word == .needs_you;
        const sf: draw.Face = if (need) .semibold else .regular;
        const sw = @min(w, draw.textWidth(st, fs, sf) + 1);
        draw.textMid(st, x2, y2, sw, fs, if (need) p.warning else p.tertiary, sf);
        x2 += sw;
        if (t.rest.len > 0 and right - x2 > 24 * scale) {
            draw.textMid(" \u{b7} ", x2, y2, 14 * scale, fs, p.tertiary, .regular);
            x2 += draw.textWidth(" \u{b7} ", fs, .regular);
        } else return;
    }
    draw.textMid(t.rest, x2, y2, @max(0, right - x2), fs, p.tertiary, .regular);
}

/// A top tab in box `r` (32 high, 36 when joined to the terminal). A pinned tab is the bare tile.
pub fn top(t: Tab, l: Looks, r: u.Rect, p: theme.Palette, scale: f64, turn: f64) void {
    const cy = r.y + r.h / 2;
    const radius = look.corner * scale;
    const joined = l.open == .joined and t.open;
    draw.saveState();
    // Joined: the bottom corners run into the terminal card, so the box is drawn taller than its clip.
    if (joined) draw.clipRound(r, 0);
    const on = box(if (joined) .{ .x = r.x, .y = r.y, .w = r.w, .h = r.h + radius } else r, radius, t, l, true, p);
    draw.restoreState();
    if (t.open and l.open == .underline) draw.fillRect(.{ .x = r.x, .y = r.y + r.h - 2 * scale, .w = r.w, .h = 2 * scale }, p.accent, 1);
    if (t.word == .needs_you and l.needs == .edge) draw.fillRound(.{ .x = r.x + 8 * scale, .y = r.y + r.h - T.edge_top_h * scale, .w = r.w - 16 * scale, .h = T.edge_top_h * scale }, scale, p.warning, 1);
    const size = T.tile_small * scale;
    if (t.pinned and !t.renaming) return tile(t, l, r.x + r.w / 2, cy, size, true, on, p, scale, turn);
    tile(t, l, r.x + 7 * scale + size / 2, cy, size, t.renaming, on, p, scale, turn);
    if (t.renaming) return;
    const x = r.x + (7 + 9) * scale + size;
    var right = r.x + r.w - 6 * scale;
    if (t.hover) {
        closeAt(right - 10 * scale, cy, p, scale);
        right -= 22 * scale;
    } else {
        if (t.dirty) {
            draw.fillDot(right - 6 * scale, cy, look.sidebar.tab_dirty * scale, p.secondary);
            right -= 14 * scale;
        }
        if (markPlace(l.state, false) == .end) if (markOf(t.word)) |m| {
            draw.stateMark(m, right - T.end_mark * scale / 2, cy, T.end_mark * scale, 0, p, on, turn);
            right -= (T.end_mark + 6) * scale;
        };
    }
    const face: draw.Face = t.face orelse if (t.open) .rounded_semibold else .rounded;
    const strong = t.open or (t.word == .needs_you and l.needs == .tint);
    draw.textMid(t.title, x, cy, @max(0, right - x), 12.5 * scale, t.tint orelse if (strong) p.text else p.secondary, face);
}

test "a mark at the end moves to the tile where there is no room" {
    const e = std.testing.expect;
    try e(markPlace(.end, false) == .end);
    try e(markPlace(.end, true) == .tile_shape);
    try e(markPlace(.dot, true) == .tile_dot);
    try e(markOf(.none) == null);
}

test "the ground of a tab: open wins over hover, hover over the amber tint" {
    const c = theme.Color.rgb;
    const ansi: [16]theme.Color = @splat(c(0x80, 0x80, 0x80));
    var p = theme.Palette.derive(c(0x15, 0x1a, 0x24), c(0xe8, 0xec, 0xf6), &ansi);
    p.warning = c(0xf2, 0xc3, 0x6b);
    const wait = Tab{ .title = "a", .word = .needs_you };
    try std.testing.expect(!ground(wait, .{}, false, p).none);
    try std.testing.expect(ground(wait, .{ .needs = .mark }, false, p).none);
    try std.testing.expectEqual(p.surface_hover, ground(.{ .title = "a", .word = .needs_you, .hover = true }, .{}, false, p).c);
    const open = Tab{ .title = "a", .open = true, .hover = true };
    try std.testing.expectEqual(p.surface_raised, ground(open, .{}, true, p).c);
    try std.testing.expectEqual(p.background, ground(open, .{ .open = .joined }, true, p).c);
    try std.testing.expect(ground(open, .{ .open = .underline }, true, p).none);
}
