//! Settings > Customizability: five choices about how a tab and the agent bar look, three looks each. Every picture is drawn by
//! the code that draws the window (ui/tabdraw.zig), with the other four choices as they are set, so a picture is what the
//! window will show. The agent bar's picture uses the bar's own sizes (`look.agent_bar`).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const config = @import("../app/config.zig");
const wnd = @import("window.zig");
const setctl = @import("setctl.zig");
const tabdraw = @import("tabdraw.zig");
const model = @import("../model/settings.zig");
const runtime = @import("../ghostty/runtime.zig");
const S = @import("settings.zig");
const L = look.settings;

const Group = struct { key: []const u8, wide: bool, looks: [3][2][]const u8 };

/// In the order of the values of the setting: the first look is the default.
const groups = [_]Group{
    .{ .key = "sidebar-rows", .wide = false, .looks = .{ .{ "Two lines", "Name, state and folder." }, .{ "One line", "Name and age, by project. Fits more tabs." }, .{ "Icons only", "Just the tiles. Names show on hover." } } },
    .{ .key = "tab-state", .wide = false, .looks = .{ .{ "Shape on the corner", "Arc, exclamation mark or check." }, .{ "Dot on the corner", "A small coloured dot." }, .{ "Shape at the end", "On the right. Icons-only and pinned tabs keep it on the icon." } } },
    .{ .key = "tab-needs", .wide = false, .looks = .{ .{ "Amber tint", "The whole tab is tinted." }, .{ "Amber edge", "A bar at the side, or a line below." }, .{ "Tile mark only", "Only the mark on the icon." } } },
    .{ .key = "tab-open", .wide = true, .looks = .{ .{ "Raised pill", "A raised block." }, .{ "Underline", "A line below the tab." }, .{ "Joined to the terminal", "Runs into the terminal, like a folder." } } },
    .{ .key = "agent-bar-size", .wide = true, .looks = .{ .{ "Slim", "Model, mode, context and stop. 36 px high." }, .{ "Text only", "Smaller words, no arrows. 28 px high." }, .{ "Roomy", "More space around it. 44 px high." } } },
};

const all_keys = blk: {
    var k: [groups.len][]const u8 = undefined;
    for (groups, 0..) |g, i| k[i] = g.key;
    break :blk k;
};

fn ctxOf(g: usize, i: usize) ?*anyopaque {
    return @ptrFromInt(1 + g * 3 + i);
}

fn at(ctx: ?*anyopaque) struct { g: usize, i: usize } {
    const n = @intFromPtr(ctx.?) - 1;
    return .{ .g = n / 3, .i = n % 3 };
}

fn chosen(g: usize) usize {
    var b: [32]u8 = undefined;
    return model.popupIndex(valuesOf(g), model.valueOf(&runtime.settings, groups[g].key, &b));
}

fn valuesOf(g: usize) []const []const u8 {
    return model.items[model.indexOf(groups[g].key).?].kind.popup.values;
}

/// The looks of the window with choice `i` of group `g` in place of the one that is set.
fn looksWith(g: usize, i: usize) tabdraw.Looks {
    var l = tabdraw.Looks.of(&runtime.settings);
    switch (g) {
        0 => l.rows = std.enums.values(config.SidebarRows)[i],
        1 => l.state = std.enums.values(config.TabState)[i],
        2 => l.needs = std.enums.values(config.TabNeeds)[i],
        3 => l.open = std.enums.values(config.TabOpen)[i],
        else => {},
    }
    return l;
}

pub fn build(f: *S.Flow) void {
    var n: usize = 0;
    for (0..groups.len) |g| n += @intFromBool(chosen(g) != 0);
    var nb: [48]u8 = undefined;
    const pal = wnd.palette;
    _ = S.label(f.doc, if (n == 0) "Everything is at its default" else std.fmt.bufPrint(&nb, "{d} changed from the default", .{n}) catch "", f.x, f.y + 5, f.w - 160, look.font.label, look.weight.regular, pal.secondary);
    if (n > 0) {
        const w = setctl.buttonWidth("Restore defaults");
        S.add(f.doc, setctl.button(.{ .x = f.x + f.w - w, .y = f.y, .w = w, .h = L.button_h }, "", "Restore defaults", .normal, null, cbRestore));
    }
    f.y += L.button_h + 10;
    for (&groups, 0..) |*g, gi| {
        S.noteKey(g.key, f.y);
        const it = model.items[model.indexOf(g.key).?];
        const tw = draw.textWidth(it.title, look.font.body, .semibold) + 8;
        const reset = chosen(gi) != 0;
        _ = S.label(f.doc, it.note, f.x + tw, f.y + 1, f.w - tw - 60, look.font.label, look.weight.regular, pal.secondary);
        if (reset) {
            var rb: [64]u8 = undefined;
            const w = setctl.linkWidth("Reset");
            S.add(f.doc, setctl.link(.{ .x = f.x + f.w - w, .y = f.y - 3, .w = w, .h = 22 }, std.fmt.bufPrint(&rb, "Reset {s}", .{it.title}) catch "Reset", "Reset", ctxOf(gi, 0), cbReset));
        }
        f.title(it.title);
        const w = if (g.wide) f.w else @floor((f.w - 2 * L.choice_gap) / 3);
        const h = if (g.wide) L.choice_wide_h else L.choice_preview_h + L.choice_text_h + @as(f64, if (S.isNarrow()) 16 else 0);
        for (g.looks, 0..) |lk, i| {
            const k: f64 = @floatFromInt(i);
            const r = u.Rect{ .x = f.x + (if (g.wide) 0 else k * (w + L.choice_gap)), .y = f.y + (if (g.wide) k * (h + L.choice_gap) else 0), .w = w, .h = h };
            const on = chosen(gi) == i;
            S.add(f.doc, setctl.custom(r, lk[0], if (i == 0) "default" else "", .radio, on, L.card_radius, paint, ctxOf(gi, i), cbPick));
        }
        f.y += (if (g.wide) 3 * h + 2 * L.choice_gap else h) + L.group_gap + 4;
    }
}

fn cbPick(ctx: ?*anyopaque, v: f64, final: bool) void {
    const c = at(ctx);
    const i: usize = if (final) c.i else @intCast(@mod(@as(i64, @intCast(c.i)) + @as(i64, @intFromFloat(v)), 3));
    if (!final) S.focusNext(groups[c.g].looks[i][0]);
    S.commit(groups[c.g].key, if (i == 0) null else valuesOf(c.g)[i]);
}

fn cbReset(ctx: ?*anyopaque, _: f64, _: bool) void {
    S.commit(groups[at(ctx).g].key, null);
}

fn cbRestore(_: ?*anyopaque, _: f64, _: bool) void {
    S.clearKeys(&all_keys);
}

/// One look: its picture, a radio mark, the name and what it does.
fn paint(ctx: ?*anyopaque, r: u.Rect, s: setctl.State) void {
    const p = wnd.palette;
    const c = at(ctx);
    const g = &groups[c.g];
    draw.fillRound(r, L.card_radius, if (s.hot) p.surface_hover else p.surface, 1);
    const in = L.choice_inset;
    const wide_w: f64 = if (S.isNarrow()) L.choice_wide_narrow_w else L.choice_wide_w;
    const pic = if (g.wide) u.Rect{ .x = r.x + in, .y = r.y + in, .w = wide_w, .h = r.h - 2 * in } else u.Rect{ .x = r.x + in, .y = r.y + in, .w = r.w - 2 * in, .h = L.choice_preview_h - in };
    draw.saveState();
    draw.clipRound(pic, 7);
    draw.fillRect(pic, p.sidebar, 1);
    const scale: f64 = if (S.isNarrow()) 0.76 else 0.86;
    const l = looksWith(c.g, c.i);
    switch (c.g) {
        0 => rowsPicture(pic, l, p, scale),
        1 => statePicture(pic, l, p, scale),
        2 => needsPicture(pic, l, p, scale),
        3 => openPicture(pic, l, p, scale),
        else => barPicture(pic, c.i, p),
    }
    draw.restoreState();
    if (s.on) draw.strokeRound(r, L.card_radius, p.accent, 1, look.stroke.emphasis) else draw.strokeRound(r, L.card_radius, p.text, if (s.hot) look.alpha.border_focused else look.alpha.border, look.stroke.hairline);
    const x = if (g.wide) pic.x + pic.w + 14 else r.x + 11;
    const y = if (g.wide) r.y + r.h / 2 - 17 else pic.y + pic.h + 9;
    const dot = u.Rect{ .x = x, .y = y + 1, .w = 14, .h = 14 };
    if (s.on) {
        draw.fillRound(dot, 7, p.accent, 1);
        draw.fillDot(dot.x + 7, dot.y + 7, 5, p.accent_fg);
    } else draw.strokeRound(dot, 7, p.text, 0.4, 1.5);
    const tx = x + 14 + 9;
    const w = r.x + r.w - 9 - tx;
    draw.textMid(g.looks[c.i][0], tx, y + 8, w, look.font.label, p.text, .semibold);
    if (c.i == 0) {
        const nw = draw.textWidth(g.looks[0][0], look.font.label, .semibold) + 7;
        if (nw + 42 < w) draw.textMid("Default", tx + nw, y + 8, w - nw, look.font.caption, p.tertiary, .regular);
    }
    draw.textWrapped(g.looks[c.i][1], .{ .x = tx, .y = y + 18, .w = w, .h = if (g.wide) 30 else 46 }, look.font.caption, p.secondary, .regular);
}

const samples = [_]tabdraw.Tab{
    .{ .title = "Fix the login bug", .rest = "website", .tile = .{ .agent = .claude }, .word = .working, .age = 48, .open = true },
    .{ .title = "Rename the API", .rest = "server", .tile = .{ .agent = .claude }, .word = .needs_you, .age = 180 },
    .{ .title = "Pricing page", .rest = "website", .tile = .{ .agent = .kiro }, .word = .done, .age = 60 },
};

fn rowsPicture(b: u.Rect, l: tabdraw.Looks, p: theme.Palette, s_in: f64) void {
    const T = look.tab;
    // Three short rows must fit.
    const s = if (l.rows == .one_line) @min(s_in, (b.h - 8) / (3 * T.one_h + 2 * T.one_gap)) else s_in;
    if (l.rows == .icons) {
        // The rail is as wide as in the window, so its tiles stand beside each other here instead of cut off below.
        const step = (T.icon_h + 8) * s;
        var x = b.x + (b.w - 3 * step) / 2;
        for (samples) |t| {
            tabdraw.row(t, l, .{ .x = x + 4 * s, .y = b.y + (b.h - T.icon_h * s) / 2, .w = T.icon_h * s, .h = T.icon_h * s }, p, s, 0);
            x += step;
        }
        return;
    }
    const h = (if (l.rows == .one_line) T.one_h else T.two_h) * s;
    const gap = (if (l.rows == .one_line) T.one_gap else look.sidebar.row_gap) * s;
    const n: usize = if (l.rows == .one_line) 3 else 2;
    const nf: f64 = @floatFromInt(n);
    var y = b.y + @max(3, (b.h - nf * h - (nf - 1) * gap) / 2);
    for (samples[0..n]) |t| {
        tabdraw.row(t, l, .{ .x = b.x + 6, .y = y, .w = b.w - 12, .h = h }, p, s, 0);
        y += h + gap;
    }
}

fn statePicture(b: u.Rect, l: tabdraw.Looks, p: theme.Palette, s_in: f64) void {
    // A tile, its name and the mark at the end share half the picture.
    const s = s_in * 0.88;
    const gap: f64 = if (l.state == .end) 4 else 6;
    const names = [_][]const u8{ "Working", "Needs you", "Done", "Idle" };
    for (names, 0..) |name, i| {
        const t: tabdraw.Tab = if (i < 3) samples[i] else .{ .title = "", .tile = .{ .agent = .claude } };
        // "Needs you" is the longest name, so its column is a little wider.
        const left = @floor(b.w * 0.46);
        const cw = if (i % 2 == 0) left else b.w - left;
        const ch = b.h / 2;
        const x = b.x + if (i % 2 == 0) 0 else left;
        const cy = b.y + (@as(f64, @floatFromInt(i / 2)) + 0.5) * ch;
        const size = look.tab.tile * s;
        tabdraw.tile(t, l, x + gap + 1 + size / 2, cy + 1, size, false, p.sidebar, p, s, 0);
        const tx = x + 2 * gap + 1 + size;
        var w = x + cw - 1 - tx;
        if (tabdraw.markPlace(l.state, false) == .end) if (tabdraw.markOf(t.word)) |m| {
            const d = look.tab.end_mark * s;
            draw.stateMark(m, x + cw - 3 - d / 2, cy, d, 0, p, p.sidebar, 0);
            w -= d + 3;
        };
        draw.textMid(name, tx, cy, w, look.font.caption, p.secondary, .regular);
    }
}

fn needsPicture(b: u.Rect, l_in: tabdraw.Looks, p: theme.Palette, s: f64) void {
    var l = l_in;
    l.rows = .two_lines; // the row beside the top tab, whatever the sidebar shows
    const T = look.tab;
    const y = b.y + (b.h - (T.two_h + T.top_h + 6) * s) / 2;
    tabdraw.row(samples[1], l, .{ .x = b.x + 8, .y = y, .w = b.w - 16, .h = T.two_h * s }, p, s, 0);
    tabdraw.top(samples[1], l, .{ .x = b.x + 8, .y = y + (T.two_h + 6) * s, .w = @min(b.w - 16, 150 * s), .h = T.top_h * s }, p, s, 0);
}

fn openPicture(b: u.Rect, l: tabdraw.Looks, p: theme.Palette, s: f64) void {
    const T = look.tab;
    const joined = l.open == .joined;
    const h = (if (joined) T.top_joined_h else T.top_h) * s;
    const floor = b.y + b.h - 14; // where the terminal starts
    draw.fillRect(.{ .x = b.x, .y = floor, .w = b.w, .h = 14 }, p.background, 1);
    var x = b.x + 8;
    const w = (b.w - 16 - 2 * T.top_gap) / 3;
    for (samples) |t| {
        tabdraw.top(t, l, .{ .x = x, .y = floor - h - @as(f64, if (joined) 0 else 4), .w = w, .h = h }, p, s, 0);
        x += w + T.top_gap;
    }
}

/// The agent bar at its real height, under a strip of terminal.
fn barPicture(b: u.Rect, i: usize, p: theme.Palette) void {
    const A = look.agent_bar;
    const h = ([_]f64{ A.height, A.text_h, A.roomy_h })[i];
    draw.fillRect(b, p.background, 1);
    const cy = b.y + b.h - h / 2;
    draw.fillRect(.{ .x = b.x, .y = b.y + b.h - h, .w = b.w, .h = look.stroke.hairline }, p.text, look.alpha.border);
    // The same parts as `ui/agentbar.zig` draws for a working agent.
    const words = i == 1;
    const fs: f64 = if (words) look.font.caption else look.font.body - 1;
    var x = b.x + A.pad;
    for ([_][]const u8{ "Opus 5.6", "Auto mode" }, 0..) |t, k| {
        const tw = @ceil(draw.textWidth(t, fs, .regular));
        draw.textMid(t, x + A.chip_pad, cy, tw + 2, fs, if (words and k == 1) p.tertiary else p.secondary, .regular);
        x += A.chip_pad * 2 + tw + A.gap;
        if (words) continue;
        draw.symbolAt("chevron.down", x - A.gap - A.chip_pad + A.chip_gap + A.chip_chev / 2, cy, look.font.caption - 3, look.weight.medium, p.tertiary, 1);
        x += A.chip_gap + A.chip_chev;
    }
    var right = b.x + b.w - A.pad_right;
    if (!words) for ([_][:0]const u8{ "ellipsis", "stop.circle" }) |sym| {
        draw.symbolAt(sym, right - A.button / 2, cy, look.font.body, look.weight.regular, p.secondary, 1);
        right -= A.button + A.gap;
    };
    const tw = @ceil(draw.textWidth("Context", look.font.caption, .regular));
    const bx = right - A.ctx_bar_w - A.ctx_pct_gap - A.ctx_pct_w;
    if (bx < x) return;
    if (bx - A.chip_gap - tw >= x) draw.textMid("Context", bx - A.chip_gap - tw, cy, tw + 1, look.font.caption, p.tertiary, .regular);
    const m = u.Rect{ .x = bx, .y = cy - A.ctx_bar_h / 2, .w = A.ctx_bar_w, .h = A.ctx_bar_h };
    draw.fillCapsule(m, p.text, 0.14);
    draw.fillCapsule(.{ .x = m.x, .y = m.y, .w = m.w * 0.38, .h = m.h }, p.accent, 1);
    draw.textMid("38%", bx + A.ctx_bar_w + A.ctx_pct_gap, cy, A.ctx_pct_w, look.font.caption, p.secondary, .regular);
}

test "each choice has as many values as looks, the default first" {
    for (groups, 0..) |g, i| {
        const it = model.items[model.indexOf(g.key).?];
        try std.testing.expectEqual(@as(usize, 3), it.kind.popup.values.len);
        var b: [32]u8 = undefined;
        try std.testing.expectEqualStrings(it.kind.popup.values[0], model.defaultOf(g.key, &b));
        _ = i;
    }
}
