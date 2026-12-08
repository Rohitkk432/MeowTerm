//! The horizontal tab strip (R7, after the reference design's `TabBar` and `TabStrip`, WorkspaceView.swift:30-1010): the tabs
//! sit in the title row after the traffic lights, 220 to 90 points wide with their names, then as first
//! letters with the active tab's name before them, then scrolling with `»N` after. A tab group has a chip
//! before its tabs and a line under them. The arithmetic is `strip_layout.zig`; this file draws the strip in
//! the title row's view and handles its clicks, drags, scrolling and menus. It shows when the Settings
//! switch "Vertical tabs" is off.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const ws = @import("../model/workspace.zig");
const geometry = @import("geometry.zig");
const sl = @import("strip_layout.zig");
const window = @import("window.zig");
const sidebar = @import("sidebar.zig");
const commands = @import("commands.zig");
const overlay = @import("overlay.zig");
const agents = @import("../agent/manager.zig");
const rowanim = @import("rowanim.zig");
const boardui = @import("boardui.zig");
const runtime = @import("../ghostty/runtime.zig");
const theme = @import("theme.zig");
const Win = window.Win;
const S = look.strip;

/// `held`: the press did not select its tab because a board is shown; the tab may be dragged onto it.
const Down = struct { tab: ?ws.Id = null, chip: ?usize = null, x: f64 = 0, close: bool = false, started: bool = false, clicks: i64 = 1, held: bool = false };

pub const State = struct {
    scroll: f64 = 0,
    hover_tab: ?usize = null,
    hover_close: bool = false,
    hover_chip: ?usize = null,
    hover_overflow: bool = false,
    down: ?Down = null,
    /// A tab being dragged: its place in the strip and how far the pointer has taken it. The tabs it
    /// passes slide a slot aside, glides kept by `anim`.
    drag_from: ?usize = null,
    drag_dx: f64 = 0,
    /// The tab the dragged one's middle rests over, and once it has rested for the dwell time, the tab the drop
    /// groups it with.
    rest: ?ws.Id = null,
    group_with: ?ws.Id = null,
    rest_gen: u64 = 0,
    anim: rowanim.Tracker = .{},
    ticking: bool = false,
    /// A working tab's spinner redraws the strip about 30 times a second.
    spin_ticking: bool = false,
};

var spin_wanted = false;

fn spinTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    if (w.dead) return;
    w.title_state.strip.spin_ticking = false;
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
}

extern fn CFAbsoluteTimeGetCurrent() f64;

fn nowMs() i64 {
    return @intFromFloat(CFAbsoluteTimeGetCurrent() * 1000.0);
}

fn chipKey(gid: ws.Id) u64 {
    return @as(u64, gid) | (1 << 62);
}

const Data = struct {
    n: usize = 0,
    ids: [sl.max_tabs]ws.Id = undefined,
    nchips: usize = 0,
    chip_gid: [sl.max_chips]ws.Id = undefined,
    strip: sl.Strip = undefined,
    /// Where the strip starts in the title row, and the room it has.
    x0: f64 = 0,
    avail: f64 = 0,
    /// Where the scrolling part starts and how wide it is.
    region_x: f64 = 0,
    active: ?usize = null,
};

fn pal() theme.Palette {
    return window.palette;
}

fn z(v: f64) f64 {
    return look.z(v);
}

fn chipWidth(g: *const ws.Group, count: usize) f64 {
    const pad = z(9);
    var width: f64 = 2 * pad;
    width += if (g.name.len == 0) z(8) else draw.textWidth(g.name, z(look.font.label), .bold);
    if (g.folded) {
        var nb: [8]u8 = undefined;
        const cs = std.fmt.bufPrint(&nb, "{d}", .{count}) catch "";
        // The count, then the point that says a tab in it works.
        width += z(look.space.sm) + draw.textWidth(cs, z(look.font.label), .medium) + z(look.space.sm) + z(look.sidebar.point);
    }
    return std.math.clamp(width, z(S.dot_chip), z(S.tab_max));
}

/// The tabs the strip shows (a folded group's are in its chip, but the open tab) and the chips among them.
pub fn compute(w: *Win, width: f64) Data {
    var d = Data{};
    var chips: [sl.max_chips]sl.Chip = undefined;
    for (w.model.items.items) |it| switch (it) {
        .tab => |t| {
            if (d.n < sl.max_tabs) {
                d.ids[d.n] = t.id;
                d.n += 1;
            }
        },
        .group => |g| {
            if (d.nchips < sl.max_chips) {
                chips[d.nchips] = .{ .id = g.id, .before = d.n, .named = chipWidth(&g, g.tabs.items.len), .folded = g.folded };
                d.chip_gid[d.nchips] = g.id;
                d.nchips += 1;
            }
            for (g.tabs.items) |t| {
                if (d.n < sl.max_tabs and (t.id == w.model.active or !g.folded)) {
                    d.ids[d.n] = t.id;
                    d.n += 1;
                }
            }
        },
    };
    geometry.setFullScreen(w.fullscreen);
    d.x0 = geometry.stripX0();
    d.avail = @max(0, geometry.stripRoomEnd(width) - d.x0);
    d.strip = sl.Strip.init(d.n, d.avail, chips[0..d.nchips]);
    d.region_x = d.x0 + (if (d.strip.name > 0) d.strip.name + S.gap else 0);
    for (d.ids[0..d.n], 0..) |id, i| if (id == w.model.active) {
        d.active = i;
    };
    return d;
}

/// How far tab `i` is from its place while a tab drags: the dragged one with the pointer, the ones it passes aside,
/// gliding there.
fn tabShift(d: *const Data, st: *const State, i: usize) f64 {
    const from = st.drag_from orelse return st.anim.sample(d.ids[i], nowMs()).dy;
    if (i == from) return st.drag_dx;
    const to = d.strip.dragTarget(from, st.drag_dx);
    return d.strip.tabShift(from, to, st.drag_dx, i) + st.anim.sample(d.ids[i], nowMs()).dy;
}

fn chipShift(d: *const Data, st: *const State, k: usize) f64 {
    const glide = st.anim.sample(chipKey(d.chip_gid[k]), nowMs()).dy;
    const from = st.drag_from orelse return glide;
    return d.strip.chipShift(from, d.strip.dragTarget(from, st.drag_dx), k) + glide;
}

/// The drag moved: tell the glides where every tab and chip now belongs (the dragged tab follows the pointer, it
/// does not glide), and keep the redraws going until they settle.
fn trackDrag(w: *Win, d: *const Data, st: *State) void {
    var keys: [sl.max_tabs + sl.max_chips]u64 = undefined;
    var tops: [sl.max_tabs + sl.max_chips]f64 = undefined;
    var n: usize = 0;
    const from = st.drag_from;
    const to = if (from) |f| d.strip.dragTarget(f, st.drag_dx) else 0;
    for (0..d.n) |i| {
        keys[n] = d.ids[i];
        tops[n] = d.strip.minX(i) + (if (from) |f| (if (i == f) 0 else d.strip.tabShift(f, to, 0, i)) else 0);
        n += 1;
    }
    for (0..d.nchips) |k| {
        keys[n] = chipKey(d.chip_gid[k]);
        tops[n] = d.strip.chipMinX(k) + (if (from) |f| d.strip.chipShift(f, to, k) else 0);
        n += 1;
    }
    const now = nowMs();
    st.anim.retarget(keys[0..n], tops[0..n], now, from != null and !overlay.reduceMotion());
    if (st.anim.active(now) and !st.ticking) {
        st.ticking = true;
        u.onMainAfter(16, @ptrFromInt(w.uid), animTick);
    }
}

fn animTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    if (w.dead) return;
    const st = &w.title_state.strip;
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    if (st.anim.active(nowMs())) {
        u.onMainAfter(16, ctx, animTick);
    } else {
        st.ticking = false;
    }
}

fn tabY(h: f64) f64 {
    return (h - z(S.tab_h)) / 2;
}

/// A tab's rectangle in the title row (flipped), scrolled.
fn tabRect(d: *const Data, st: *const State, i: usize, h: f64) u.Rect {
    return .{ .x = d.region_x + d.strip.minX(i) - st.scroll + tabShift(d, st, i), .y = tabY(h), .w = d.strip.tab, .h = z(S.tab_h) };
}

fn chipRect(d: *const Data, st: *const State, k: usize, h: f64) u.Rect {
    const ch = z(S.dot_chip); // the chip is as high as a nameless one is wide
    return .{ .x = d.region_x + d.strip.chipMinX(k) - st.scroll + chipShift(d, st, k), .y = (h - ch) / 2, .w = d.strip.chip_w[k], .h = ch };
}

fn overflowRect(d: *const Data, h: f64) u.Rect {
    return .{ .x = d.region_x + d.strip.visible + S.gap, .y = tabY(h), .w = S.overflow, .h = z(S.tab_h) };
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn inRegion(d: *const Data, x: f64) bool {
    return x >= d.region_x and x < d.region_x + d.strip.visible;
}

fn clampScroll(d: *const Data, st: *State) void {
    st.scroll = std.math.clamp(st.scroll, 0, @max(0, d.strip.content() - d.strip.visible));
}

// Showing the active tab

/// Scrolls the active tab into view, clear of the soft edges. Called after every model change.
pub fn reveal(w: *Win) void {
    if (runtime.settings.vertical_tabs) return;
    const width = w.title_view.getProperty(u.Rect, "bounds").w;
    const d = compute(w, width);
    const st = &w.title_state.strip;
    if (!d.strip.overflows) {
        st.scroll = 0;
        return;
    }
    if (d.active) |i| if (d.strip.reveal(i, st.scroll)) |to| {
        st.scroll = to;
    };
    clampScroll(&d, st);
}

// Drawing

extern fn NSRectClip(r: u.Rect) void;

pub fn drawStrip(w: *Win, b: u.Rect) void {
    const d = compute(w, b.w);
    const st = &w.title_state.strip;
    clampScroll(&d, st);
    const p = pal();
    const h = b.h;
    spin_wanted = false;
    defer if (spin_wanted and !st.spin_ticking and u.windowShown(w.ns)) {
        st.spin_ticking = true;
        u.onMainAfter(sidebar.anim_ms, @ptrFromInt(w.uid), spinTick);
    };
    // The active tab's name stands before the strip while the tabs show letters.
    if (d.strip.name > 0) if (d.active) |ai| if (w.model.tab(d.ids[ai])) |t| {
        const tint: theme.Color = if (t.color) |c| groupColor(c) else p.text;
        draw.textMid(w.model.displayTitle(t.id), d.x0 + z(look.space.sm), h / 2, d.strip.name - z(look.space.sm), z(look.font.body), tint, if (t.isPreview()) .italic else .regular);
    };
    // The scrolling part is clipped to its width.
    draw.saveState();
    NSRectClip(.{ .x = d.region_x, .y = 0, .w = d.strip.visible, .h = h });
    var gi: usize = 0;
    while (gi < d.nchips) : (gi += 1) drawChip(w, &d, st, gi, h, p);
    for (0..d.n) |i| if (st.drag_from == null or st.drag_from.? != i) drawTab(w, &d, st, i, h, p);
    drawGroupLines(w, &d, st, h, p);
    // The dragged tab is over the others.
    if (st.drag_from) |f| if (f < d.n) drawTab(w, &d, st, f, h, p);
    draw.restoreState();
    // Soft edges where tabs go on past the strip.
    const sh = d.strip.shown(st.scroll);
    if (d.strip.overflows) {
        if (sh.leading) fade(.{ .x = d.region_x, .y = 0, .w = z(S.fade), .h = h }, true, p);
        if (sh.trailing) fade(.{ .x = d.region_x + d.strip.visible - z(S.fade), .y = 0, .w = z(S.fade), .h = h }, false, p);
        const o = overflowRect(&d, h);
        if (st.hover_overflow) draw.fillRound(o, z(look.radius.control), p.surface, 1);
        var nb: [12]u8 = undefined;
        const label = std.fmt.bufPrint(&nb, "»{d}", .{d.strip.hidden(sh)}) catch "»";
        const lw = draw.textWidth(label, z(look.font.label), .medium);
        draw.textMid(label, o.x + (o.w - lw) / 2, h / 2, lw + 2, z(look.font.label), if (st.hover_overflow) p.text else p.secondary, .medium);
    }
}

fn fade(r: u.Rect, leading: bool, p: theme.Palette) void {
    const clear = draw.col(p.background, 0);
    const solid = draw.col(p.background, 1);
    const g = u.cls("NSGradient").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithStartingColor:endingColor:", .{ (if (leading) solid else clear).value, (if (leading) clear else solid).value });
    g.msgSend(void, "drawInRect:angle:", .{ r, @as(f64, 0) });
    g.msgSend(void, "release", .{});
}

fn groupColor(i: u8) theme.Color {
    return pal().group[i % 8];
}

fn drawChip(w: *Win, d: *const Data, st: *const State, k: usize, h: f64, p: theme.Palette) void {
    _ = p;
    const g = w.model.group(d.chip_gid[k]) orelse return;
    const r = chipRect(d, st, k, h);
    if (r.x + r.w < d.region_x or r.x > d.region_x + d.strip.visible) return;
    const c = groupColor(g.color);
    const hot = st.hover_chip != null and st.hover_chip.? == k;
    draw.fillRound(r, z(look.radius.chip), c, if (hot) 0.25 else look.alpha.group_wash);
    const dot_only = r.w <= z(S.dot_chip) + 0.5 or g.name.len == 0;
    if (dot_only) return draw.fillDot(r.x + r.w / 2, r.y + r.h / 2, z(8), c);
    var x = r.x + z(9);
    const nw = draw.textWidth(g.name, z(look.font.label), .bold);
    draw.textMid(g.name, x, r.y + r.h / 2, @min(nw + 2, r.w - z(18)), z(look.font.label), c, .bold);
    x += nw + z(look.space.sm);
    if (g.folded) {
        var nb: [8]u8 = undefined;
        const cs = std.fmt.bufPrint(&nb, "{d}", .{g.tabs.items.len}) catch "";
        draw.textMid(cs, x, r.y + r.h / 2, r.x + r.w - x, z(look.font.label), c, .medium);
        // The point: a tab in it works (the text colour), or waits for an answer (sand).
        const st_g = agents.groupState(w, g);
        if (st_g != .idle) {
            const px = x + draw.textWidth(cs, z(look.font.label), .medium) + z(look.space.sm) + z(3);
            const pc = if (st_g == .waiting) pal().group[3] else pal().text;
            draw.fillDot(px, r.y + r.h / 2, z(look.sidebar.point), pc);
        }
    }
}

/// A line of the group's colour under the tabs of an open group, from its chip to its last tab.
fn drawGroupLines(w: *Win, d: *const Data, st: *const State, h: f64, p: theme.Palette) void {
    _ = p;
    for (0..d.nchips) |k| {
        const g = w.model.group(d.chip_gid[k]) orelse continue;
        if (g.folded and d.n == 0) continue;
        var last: ?usize = null;
        var i: usize = 0;
        while (i < d.n) : (i += 1) if (w.model.groupOf(d.ids[i])) |gid| {
            if (gid == g.id) last = i;
        };
        const end = last orelse continue;
        const x0 = d.region_x + d.strip.chipMinX(k) - st.scroll + z(4);
        const x1 = d.region_x + d.strip.maxX(end) - st.scroll - z(4);
        if (x1 > x0) draw.fillRound(.{ .x = x0, .y = tabY(h) + z(S.tab_h) + 1, .w = x1 - x0, .h = z(S.group_line) }, 1, groupColor(g.color), look.alpha.group_line);
    }
}

fn drawTab(w: *Win, d: *const Data, st: *const State, i: usize, h: f64, p: theme.Palette) void {
    const t = w.model.tab(d.ids[i]) orelse return;
    const r = tabRect(d, st, i, h);
    if (r.x + r.w < d.region_x or r.x > d.region_x + d.strip.visible) return;
    const active = d.ids[i] == w.model.active;
    const hovered = st.hover_tab != null and st.hover_tab.? == i;
    const radius = z(look.radius.control); // The reference design `TabItem`: `Radius.control` for the active, hover and drop fills (N20)
    if (active) draw.fillRound(r, radius, p.accent, look.alpha.selected_focused) else if (hovered) draw.fillRound(r, radius, p.accent, look.alpha.tab_hover);
    const gid = w.model.groupOf(t.id);
    // A dragged tab that rested on this one: its outline and wash, in its group's colour or the one a new group takes.
    if (st.group_with != null and st.group_with.? == t.id) {
        const c = if (gid) |g| groupColor(w.model.group(g).?.color) else groupColor(w.model.firstUnusedColor());
        draw.fillRound(r, radius, c, look.alpha.group_target);
        draw.strokeDashed(r, radius, c, 1, look.stroke.outline, look.stroke.dash_on, look.stroke.dash_off);
    }
    if (gid) |g| if (w.model.group(g)) |grp| {
        draw.fillRect(.{ .x = r.x, .y = r.y + z(4), .w = z(2), .h = r.h - z(8) }, groupColor(grp.color), look.alpha.group_line);
    };
    const tint: ?theme.Color = if (t.color) |c| groupColor(c) else null;
    const cy = r.y + r.h / 2;
    const mark_cx = r.x + sl.markCx(d.strip.label, r.w);
    const kind = agents.entryOfTab(w, t.id);
    const claude: ?agents.Provider = if (kind) |e| (if (e.reading()) |rd| rd.provider else null) else null;
    const working = agents.tabWorking(w, t.id);
    if (working and claude != null and !overlay.reduceMotion()) spin_wanted = true;
    sidebar.drawTabMark(t, i + 1, mark_cx, cy, active, tint orelse p.secondary, claude, working, agents.boardState(w, t.id));
    if (t.badge) draw.fillDot(mark_cx + z(look.sidebar.mark_box) / 2 + z(look.sidebar.badge_dx) - z(look.sidebar.badge) / 2, cy - z(look.sidebar.mark_box) / 2 + z(look.sidebar.badge_dy) + z(look.sidebar.badge) / 2, z(look.sidebar.badge), p.accent);
    // A file deleted on disk: struck through, in the danger colour.
    const gone = if (w.model.filePathOf(t.id)) |fp| sidebar.fileGone(fp) else false;
    const label_color = if (gone) p.danger else tint orelse if (active) p.text else p.secondary;
    const text_x = r.x + sl.textX(d.strip.label);
    const close_cx = r.x + r.w - sl.closeFromRight();
    const roomy = d.strip.label != .mark and r.w >= z(S.tab_letters);
    const show_close = roomy and (hovered or active);
    const right = if (show_close) close_cx - z(look.sidebar.close_box) / 2 - z(look.space.xs) else r.x + r.w - z(look.space.md);
    const title = w.model.displayTitle(t.id);
    const face: draw.Face = if (gone) .strike else if (t.isPreview()) .italic else .regular;
    switch (d.strip.label) {
        .name => draw.textMid(title, text_x, cy, @max(0, right - text_x), z(look.font.body), label_color, face),
        .letters => {
            const shown = sl.letters(title, @max(0, right - text_x), z(7));
            draw.textMid(shown, text_x, cy, @max(0, right - text_x), z(look.font.body), label_color, face);
        },
        .mark => {},
    }
    if (roomy) {
        if (t.pinned) draw.symbolAt("pin.fill", close_cx, cy, z(look.font.glyph_close), look.weight.regular, if (hovered or active) p.accent else p.tertiary, 1) else if (t.isDirty() and !(hovered and st.hover_close)) draw.fillDot(close_cx, cy, z(look.sidebar.tab_dirty), p.text) else if (show_close) draw.symbolAt("xmark", close_cx, cy, z(look.font.glyph_close), look.weight.bold, p.secondary, 1);
    }
}

// Mouse. Points are in the title row's coordinates (flipped).

const Hit = union(enum) { none, tab: usize, tab_close: usize, chip: usize, overflow };

fn hitAt(_: *Win, d: *const Data, st: *const State, p: u.Point, h: f64) Hit {
    if (d.strip.overflows and inRect(overflowRect(d, h), p)) return .overflow;
    if (!inRegion(d, p.x)) return .none;
    for (0..d.nchips) |k| if (inRect(chipRect(d, st, k, h), p)) return .{ .chip = k };
    for (0..d.n) |i| {
        const r = tabRect(d, st, i, h);
        if (!inRect(r, p)) continue;
        const roomy = d.strip.label != .mark and r.w >= z(S.tab_letters);
        const close_cx = r.x + r.w - sl.closeFromRight();
        if (roomy and @abs(p.x - close_cx) <= z(look.sidebar.close_hit) / 2) return .{ .tab_close = i };
        return .{ .tab = i };
    }
    return .none;
}

pub fn moved(w: *Win, p: u.Point, h: f64, width: f64) bool {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    const hit = hitAt(w, &d, st, p, h);
    var tab: ?usize = null;
    var close = false;
    var chip: ?usize = null;
    var of = false;
    switch (hit) {
        .tab => |i| tab = i,
        .tab_close => |i| {
            tab = i;
            close = true;
        },
        .chip => |k| chip = k,
        .overflow => of = true,
        .none => {},
    }
    const changed = tab != st.hover_tab or close != st.hover_close or chip != st.hover_chip or of != st.hover_overflow;
    st.hover_tab = tab;
    st.hover_close = close;
    st.hover_chip = chip;
    st.hover_overflow = of;
    if (changed) w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    return hit != .none;
}

pub fn exited(w: *Win) void {
    const st = &w.title_state.strip;
    st.hover_tab = null;
    st.hover_close = false;
    st.hover_chip = null;
    st.hover_overflow = false;
}

/// True when the click was the strip's.
pub fn down(w: *Win, p: u.Point, h: f64, width: f64, clicks: i64) bool {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    switch (hitAt(w, &d, st, p, h)) {
        .none => return false,
        .overflow => {
            hiddenMenu(w, &d, st, h);
            return true;
        },
        .chip => |k| {
            st.down = .{ .chip = k, .x = p.x };
            return true;
        },
        .tab_close => |i| {
            st.down = .{ .tab = d.ids[i], .x = p.x, .close = true };
            return true;
        },
        .tab => |i| {
            // Over a board a chat tab is not selected on press: the board stays shown to take it.
            const hold = boardShown(w) and !(if (w.model.tab(d.ids[i])) |t| t.isBoard() else true);
            st.down = .{ .tab = d.ids[i], .x = p.x, .clicks = clicks, .held = hold };
            // A tab is selected on press, as in the sidebar.
            if (d.ids[i] != w.model.active and !hold) commands.selectTab(w, d.ids[i]);
            return true;
        },
    }
}

fn boardShown(w: *Win) bool {
    const t = w.model.tab(w.model.active) orelse return false;
    return t.isBoard();
}

/// The tab whose middle third the dragged tab's middle is over.
fn restingOn(d: *const Data, from: usize, dx: f64) ?usize {
    const to = d.strip.dragTarget(from, dx);
    const k: usize = if (dx > 0) to + 1 else if (dx < 0 and to > 0) to - 1 else return null;
    if (k == from or k >= d.n) return null;
    const c = d.strip.minX(from) + d.strip.tab / 2 + dx;
    return if (@abs(c - (d.strip.minX(k) + d.strip.maxX(k)) / 2) <= d.strip.tab / 6) k else null;
}

var dwell_win: ?*Win = null;

fn dwellFired(ctx: ?*anyopaque) callconv(.c) void {
    const w = dwell_win orelse return;
    if (w.dead) return;
    const st = &w.title_state.strip;
    if (st.drag_from == null or st.rest == null or st.rest_gen + 1 != @intFromPtr(ctx.?)) return;
    st.group_with = st.rest;
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
}

pub fn dragged(w: *Win, p: u.Point, _: f64, width: f64) bool {
    const st = &w.title_state.strip;
    var dn = st.down orelse return false;
    if (dn.tab == null or dn.close) return true;
    if (!dn.started and @abs(p.x - dn.x) < z(look.sidebar.drag_threshold)) return true;
    dn.started = true;
    st.down = dn;
    const d = compute(w, width);
    const i = std.mem.indexOfScalar(ws.Id, d.ids[0..d.n], dn.tab.?) orelse return true;
    // The tab follows the pointer, kept within the strip; the ones it passes slide aside.
    st.drag_from = i;
    st.drag_dx = d.strip.clampDrag(i, p.x - dn.x);
    // Over the board it shows the ghost of where the tab would land; no grouping there.
    const over_board = dn.held and boardui.incomingHover(w, dn.tab.?, w.title_view, p);
    const rest: ?ws.Id = if (!over_board) (if (restingOn(&d, i, st.drag_dx)) |k| d.ids[k] else null) else null;
    if (rest != st.rest) {
        st.rest = rest;
        st.group_with = null;
        st.rest_gen += 1;
        if (rest != null) {
            dwell_win = w;
            u.onMainAfter(geometry.dwell_ms, @ptrFromInt(st.rest_gen + 1), dwellFired);
        }
    }
    trackDrag(w, &d, st);
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

pub fn up(w: *Win, p: u.Point, h: f64, width: f64) bool {
    const st = &w.title_state.strip;
    const dn = st.down orelse return false;
    st.down = null;
    const from = st.drag_from;
    const dx = st.drag_dx;
    const group_with = st.group_with;
    st.drag_from = null;
    st.drag_dx = 0;
    st.rest = null;
    st.group_with = null;
    st.rest_gen += 1;
    st.anim.retarget(&.{}, &.{}, nowMs(), false);
    if (dn.held) _ = boardui.incomingClear(w);
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    const d = compute(w, width);
    if (dn.chip) |k| {
        if (hitAt(w, &d, st, p, h) == .chip and hitAt(w, &d, st, p, h).chip == k) {
            const gid = d.chip_gid[k];
            if (w.model.group(gid)) |g| w.model.setFolded(gid, !g.folded);
            window.changed(w);
        }
        return true;
    }
    const id = dn.tab orelse return true;
    if (dn.close) {
        const hit = hitAt(w, &d, st, p, h);
        if (hit == .tab_close and d.ids[hit.tab_close] == id and !(if (w.model.tab(id)) |pt| pt.pinned else false)) commands.closeTabUser(w, id);
        return true;
    }
    if (dn.started) {
        if (dn.held and boardui.incomingDrop(w, id, w.title_view, p)) return true;
        // A tab that rested on another one is grouped with it.
        if (group_with) |other| {
            const had = w.model.groupOf(other) != null;
            const gid = w.model.groupOnto(id, other) catch null;
            commands.selectTab(w, id);
            window.changed(w);
            if (gid) |g| if (!had) sidebar.deferRename(w, true, g);
            return true;
        }
        if (dn.held) commands.selectTab(w, id);
        if (from) |f| {
            const to = d.strip.dragTarget(f, dx);
            // The tab glides from where it was let go into its slot; the others are already there.
            if (!overlay.reduceMotion()) {
                const steps: f64 = @as(f64, @floatFromInt(to)) - @as(f64, @floatFromInt(f));
                st.anim.seed(id, dx - steps * d.strip.slot(), nowMs());
                if (!st.ticking) {
                    st.ticking = true;
                    u.onMainAfter(16, @ptrFromInt(w.uid), animTick);
                }
            }
            // Lands before the tab it took the place of (after it when moving right).
            if (to != f) moveTo(w, id, d.ids[0..d.n], if (to > f) to + 1 else to);
        }
        return true;
    }
    if (dn.held) commands.selectTab(w, id);
    // A double click on a preview keeps it (VS Code, the reference design `keep`).
    if (dn.clicks >= 2) {
        w.model.keepOpen(id);
        window.changed(w);
    }
    return true;
}

/// A dragged tab lands in the gap before shown tab `gap` (`n` for the end).
fn moveTo(w: *Win, id: ws.Id, shown: []const ws.Id, gap: usize) void {
    const row: usize = if (gap >= shown.len) w.rows.items.len else sidebar.rowOfTab(w, shown[gap]) orelse return;
    const place = w.model.dropPlace(w.rows.items, row, false);
    w.model.moveTab(id, place) catch return;
    window.changed(w);
}

pub fn rightDown(w: *Win, p: u.Point, h: f64, width: f64) bool {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    switch (hitAt(w, &d, st, p, h)) {
        .tab, .tab_close => |i| {
            const row = sidebar.rowOfTab(w, d.ids[i]) orelse return true;
            sidebar.tabMenuAt(w, w.title_view, p, row);
            return true;
        },
        .chip => |k| {
            const row = sidebar.rowOfGroup(w, d.chip_gid[k]) orelse return true;
            sidebar.groupMenuAt(w, w.title_view, p, row);
            return true;
        },
        else => return false,
    }
}

pub fn scroll(w: *Win, p: u.Point, dx: f64, dy: f64, width: f64) bool {
    const d = compute(w, width);
    if (!d.strip.overflows or !inRegion(&d, p.x)) return false;
    const st = &w.title_state.strip;
    st.scroll -= if (@abs(dx) > @abs(dy)) dx else dy;
    clampScroll(&d, st);
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
    return true;
}

pub fn tooltip(w: *Win, p: u.Point, h: f64, width: f64) ?[]const u8 {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    return switch (hitAt(w, &d, st, p, h)) {
        .tab => |i| w.model.displayTitle(d.ids[i]),
        .tab_close => "Close Tab",
        .overflow => "Hidden tabs",
        .chip => |k| if (w.model.group(d.chip_gid[k])) |g| g.name else null,
        .none => null,
    };
}

// »N: the tabs out of view

fn hiddenMenu(w: *Win, d: *const Data, st: *const State, h: f64) void {
    const sh = d.strip.shown(st.scroll);
    var arena = std.heap.ArenaAllocator.init(std.heap.c_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var items: std.ArrayList(overlay.Item) = .empty;
    for (0..d.n) |i| {
        if (!sh.hides(i)) continue;
        const title = a.dupe(u8, w.model.displayTitle(d.ids[i])) catch return;
        items.append(a, .{ .title = title, .tag = @intCast(d.ids[i]) }) catch return;
    }
    if (items.items.len == 0) return;
    const o = overflowRect(d, h);
    overlay.showMenu(w.ns, w.title_view, .{ .x = o.x, .y = o.y + o.h }, items.items, w, hiddenPicked);
}

fn hiddenPicked(ctx: ?*anyopaque, tag: i64) void {
    const w: *Win = @ptrCast(@alignCast(ctx.?));
    if (w.dead) return;
    commands.selectTab(w, @intCast(tag));
}
