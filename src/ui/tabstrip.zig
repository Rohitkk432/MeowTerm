//! The tab strip in the title row, for the layout with the tabs on top (`vertical-tabs = false`). Tabs are drawn by `tabdraw.top`,
//! `strip_layout.zig` does the arithmetic, and this file handles clicks, drags, scrolling and the keyboard. The title row's view
//! calls in; points are in its coordinates (flipped).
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
const rename = @import("rename.zig");
const runtime = @import("../ghostty/runtime.zig");
const tabdraw = @import("tabdraw.zig");
const theme = @import("theme.zig");
const titlerow = @import("titlerow.zig");
const a11y = @import("a11y.zig");
const a11y_text = @import("a11y_text.zig");
const Win = window.Win;
const T = look.tab;
const z = look.z;

/// `held`: the press did not select its tab because a board is shown; the tab may be dragged onto it.
const Down = struct { id: ws.Id, chip: bool = false, x: f64 = 0, grip: f64 = 0, close: bool = false, clicks: i64 = 1, held: bool = false };

/// A tab being dragged: the slot it would take among the other cells, and where its left edge is drawn (strip coordinates).
const Drag = struct { id: ws.Id, slot: usize, x: f64 };

pub const State = struct {
    scroll: f64 = 0,
    /// A smooth scroll: where it started and when (milliseconds); `scroll` is where it ends.
    scroll_from: f64 = 0,
    scroll_at: i64 = 0,
    hover: ?ws.Id = null,
    hover_chip: ?ws.Id = null,
    down: ?Down = null,
    drag: ?Drag = null,
    /// The tab or folded group that the dragged tab rests over, and once it has rested for the dwell time, what the drop joins.
    rest: ?ws.Id = null,
    join: ?ws.Id = null,
    rest_gen: u64 = 0,
    anim: rowanim.Tracker = .{},
    ticking: bool = false,
    spin_ticking: bool = false,
};

const scroll_ms = 160;

fn redrawRow(w: *Win) void {
    w.title_view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The next step of the working arc.
fn spinTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    w.title_state.strip.spin_ticking = false;
    redrawRow(w);
}

/// Frames for the glides and the scroll, until both have ended.
fn animTick(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    const st = &w.title_state.strip;
    redrawRow(w);
    if (st.anim.active(u.nowMs()) or u.nowMs() - st.scroll_at < scroll_ms) return u.onMainAfter(16, ctx, animTick);
    st.ticking = false;
}

fn startTicking(w: *Win) void {
    if (w.title_state.strip.ticking) return;
    w.title_state.strip.ticking = true;
    u.onMainAfter(16, @ptrFromInt(w.uid), animTick);
}

const Data = struct {
    n: usize = 0,
    cells: [sl.max_cells]sl.Cell = undefined,
    strip: sl.Strip = undefined,
    /// Where the strip starts in the title row.
    x0: f64 = 0,

    fn add(d: *Data, c: sl.Cell) void {
        if (d.n >= sl.max_cells) return;
        d.cells[d.n] = c;
        d.n += 1;
    }

    fn find(d: *const Data, chip: bool, id: ws.Id) ?usize {
        for (d.cells[0..d.n], 0..) |c, i| if (c.id == id and (c.kind == .chip) == chip) return i;
        return null;
    }
};

fn chipWidth(w: *Win, g: *const ws.Group) f64 {
    var nb: [8]u8 = undefined;
    const fs = z(look.font.label);
    var width = 2 * z(8) + draw.textWidth(g.name, fs, .semibold) + 1;
    if (g.icon != null) width += z(18);
    if (!g.folded) return @min(width, z(T.top_max));
    width += z(5) + draw.textWidth(std.fmt.bufPrint(&nb, "{d}", .{g.tabs.items.len}) catch "", fs, .medium);
    if (agents.groupState(w, g) != .idle) width += z(5 + T.end_mark);
    return @min(width, z(T.top_max));
}

/// The cells of the strip and their places: pinned tabs, then the rest in the model's order. A folded group shows its chip and,
/// when it holds the open tab, that tab. While a tab is dragged it stands in the slot it would take.
/// `titlerow.sync` must have told geometry about the pills first.
pub fn compute(w: *Win, width: f64) Data {
    var d = Data{ .x0 = geometry.rowInsetX() };
    const cellOf = struct {
        fn f(win: *Win, t: *const ws.Tab) sl.Cell {
            const plain = t.kind() == .terminal and (if (agents.entryOfTab(win, t.id)) |e| e.reading() == null else true);
            return .{ .id = t.id, .open = t.id == win.model.active, .kind = if (t.pinned) .pinned else if (plain) .shell else .tab, .fixed = rename.tabWidth(win, t.id) orelse 0 };
        }
    }.f;
    for ([_]bool{ true, false }) |pins| for (w.model.items.items) |*it| switch (it.*) {
        .tab => |*t| if (t.pinned == pins) d.add(cellOf(w, t)),
        .group => |*g| {
            if (!pins) d.add(.{ .id = g.id, .kind = .chip, .fixed = chipWidth(w, g) });
            for (g.tabs.items) |*t| if (t.pinned == pins and (pins or !g.folded or t.id == w.model.active)) d.add(cellOf(w, t));
        },
    };
    if (w.title_state.strip.drag) |dr| if (d.find(false, dr.id)) |i| {
        const c = d.cells[i];
        const to = @min(dr.slot, d.n - 1);
        if (to > i) std.mem.copyForwards(sl.Cell, d.cells[i..to], d.cells[i + 1 .. to + 1]) else std.mem.copyBackwards(sl.Cell, d.cells[to + 1 .. i + 1], d.cells[to..i]);
        d.cells[to] = c;
    };
    d.strip = sl.Strip.init(d.cells[0..d.n], @max(0, geometry.titleRoomEnd(width) - d.x0));
    return d;
}

/// Where + goes: after the last tab.
pub fn endX(d: *const Data) f64 {
    return d.x0 + d.strip.pins + d.strip.visible + (if (d.strip.visible > 0) z(look.space.xs) else 0);
}

fn scrollNow(st: *const State) f64 {
    const t = @as(f64, @floatFromInt(u.nowMs() - st.scroll_at)) / scroll_ms;
    if (t >= 1 or t < 0) return st.scroll;
    const left = 1 - t;
    return st.scroll_from + (st.scroll - st.scroll_from) * (1 - left * left * left);
}

fn cellKey(c: sl.Cell) u64 {
    return if (c.kind == .chip) c.id | (1 << 62) else c.id;
}

/// The box of cell `i` in the title row, scrolled and with its glide.
fn rectOf(d: *const Data, st: *const State, i: usize) u.Rect {
    const c = d.cells[i];
    const joined = c.open and runtime.settings.tab_open == .joined;
    const h: f64 = if (c.kind == .chip) z(look.title_row.chip_h) else if (joined) z(T.top_joined_h) else z(T.top_h);
    const row_h = geometry.titleRowH();
    const shift = if (st.drag != null and st.drag.?.id == c.id and c.kind != .chip) st.drag.?.x - d.strip.x[i] else st.anim.sample(cellKey(c), u.nowMs()).dy;
    const scrolled = if (i < d.strip.npins) 0 else scrollNow(st);
    return .{ .x = d.x0 + d.strip.x[i] + shift - scrolled, .y = if (joined) row_h - h else (row_h - h) / 2, .w = d.strip.w[i], .h = h };
}

fn synced(w: *Win) Data {
    const b = w.title_view.getProperty(u.Rect, "bounds");
    titlerow.sync(w, b.w, b.h);
    return compute(w, b.w);
}

/// The box of a tab in the title row; null when it has none (its group is folded).
pub fn tabBox(w: *Win, id: ws.Id) ?u.Rect {
    const d = synced(w);
    return rectOf(&d, &w.title_state.strip, d.find(false, id) orelse return null);
}

pub fn chipBox(w: *Win, gid: ws.Id) ?u.Rect {
    const d = synced(w);
    return rectOf(&d, &w.title_state.strip, d.find(true, gid) orelse return null);
}

/// Scrolls the open tab into view, clear of the soft edges. Called after every model change.
pub fn reveal(w: *Win) void {
    if (runtime.settings.vertical_tabs) return;
    const d = synced(w);
    const st = &w.title_state.strip;
    if (st.drag != null) return;
    // A tab that is being renamed stays in view, also when it is not the open one.
    const shown = if (w.side_state.editing) |e| (if (e.is_group) w.model.active else e.id) else w.model.active;
    const to = if (d.find(false, shown)) |i| d.strip.reveal(i, st.scroll) else std.math.clamp(st.scroll, 0, d.strip.maxScroll());
    if (@abs(to - st.scroll) > 0.5) {
        st.scroll_from = scrollNow(st);
        st.scroll_at = if (overlay.reduceMotion() or w.side_state.editing != null) 0 else u.nowMs();
        st.scroll = to;
        startTicking(w);
    }
    track(w, &d, !overlay.reduceMotion() and w.side_state.editing == null);
}

/// Tells the glides where every cell now belongs. The dragged tab follows the pointer and does not glide.
fn track(w: *Win, d: *const Data, animate: bool) void {
    const st = &w.title_state.strip;
    var keys: [sl.max_cells]u64 = undefined;
    for (d.cells[0..d.n], 0..) |c, i| keys[i] = cellKey(c);
    st.anim.retarget(keys[0..d.n], d.strip.x[0..d.n], u.nowMs(), animate);
    if (st.anim.active(u.nowMs())) startTicking(w);
}

// Drawing

extern fn NSRectClip(r: u.Rect) void;

pub fn drawStrip(w: *Win, b: u.Rect, focused: bool) void {
    const d = compute(w, b.w);
    const st = &w.title_state.strip;
    st.scroll = std.math.clamp(st.scroll, 0, d.strip.maxScroll());
    const p = window.palette;
    const pos = scrollNow(st);
    const s = &d.strip;
    const region = u.Rect{ .x = d.x0 + s.pins, .y = 0, .w = s.visible, .h = b.h };
    var spin = false;
    const held_i: ?usize = if (st.drag) |dr| d.find(false, dr.id) else null;
    // The part that scrolls, clipped to its width; then the pinned tabs, which stay; the dragged tab over all of them.
    draw.saveState();
    NSRectClip(region);
    for (s.npins..d.n) |i| if (i != held_i) drawCell(w, &d, st, i, focused, &spin);
    draw.restoreState();
    if (pos > 0.5) fade(.{ .x = region.x, .y = 0, .w = z(T.top_fade), .h = b.h }, true, p);
    if (pos < s.maxScroll() - 0.5) fade(.{ .x = region.x + region.w - z(T.top_fade), .y = 0, .w = z(T.top_fade), .h = b.h }, false, p);
    for (0..s.npins) |i| if (i != held_i) drawCell(w, &d, st, i, focused, &spin);
    if (held_i) |i| drawCell(w, &d, st, i, focused, &spin);
    if (spin and !st.spin_ticking and !overlay.reduceMotion() and u.windowShown(w.ns)) {
        st.spin_ticking = true;
        u.onMainAfter(sidebar.anim_ms, @ptrFromInt(w.uid), spinTick);
    }
}

fn fade(r: u.Rect, leading: bool, p: theme.Palette) void {
    const clear = draw.col(p.sidebar, 0);
    const solid = draw.col(p.sidebar, 1);
    const g = u.cls("NSGradient").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithStartingColor:endingColor:", .{ (if (leading) solid else clear).value, (if (leading) clear else solid).value });
    g.msgSend(void, "drawInRect:angle:", .{ r, @as(f64, 0) });
    g.msgSend(void, "release", .{});
}

fn drawCell(w: *Win, d: *const Data, st: *const State, i: usize, focused: bool, spin: *bool) void {
    const c = d.cells[i];
    const p = window.palette;
    const r = rectOf(d, st, i);
    const held = st.drag != null and st.drag.?.id == c.id and c.kind != .chip;
    const joins = st.join != null and st.join.? == c.id;
    if (c.kind == .chip) return drawChip(w, c.id, r, joins or (st.hover_chip != null and st.hover_chip.? == c.id));
    var fb: sidebar.FaceBuf = .{};
    var t = sidebar.faceOf(w, c.id, &fb) orelse return;
    t.hover = c.kind != .pinned and st.hover != null and st.hover.? == c.id and st.drag == null;
    t.focused = (focused and c.open) or agents.flashing(w.uid, c.id, u.nowMs());
    if (t.word == .working) spin.* = true;
    if (t.group) |gc| draw.fillRect(.{ .x = r.x + z(4), .y = (geometry.titleRowH() + z(T.top_h)) / 2 + z(1), .w = r.w - z(8), .h = z(2) }, gc, look.alpha.group_line);
    draw.saveState();
    defer draw.restoreState();
    if (held) draw.setAlpha(look.alpha.drag_ghost);
    tabdraw.top(t, tabdraw.Looks.of(&runtime.settings), r, p, look.scale, sidebar.arcTurn());
    if (joins) {
        const jc = t.group orelse sidebar.groupColor(w.model.firstUnusedColor());
        draw.fillRound(r, z(look.corner), jc, look.alpha.group_target);
        draw.strokeDashed(r, z(look.corner), jc, 1, look.stroke.outline, look.stroke.dash_on, look.stroke.dash_off);
    }
}

fn drawChip(w: *Win, gid: ws.Id, r: u.Rect, hot: bool) void {
    const g = w.model.group(gid) orelse return;
    const p = window.palette;
    const c = sidebar.groupColor(g.color);
    draw.fillRound(r, z(6), c, if (hot) 0.30 else 0.18);
    const cy = r.y + r.h / 2;
    const fs = z(look.font.label);
    var x = r.x + z(8);
    if (g.icon != null) {
        sidebar.groupMark(g, x + z(7), cy, p);
        x += z(18);
    }
    var right = r.x + r.w - z(8);
    if (g.folded) {
        const mark: ?draw.Mark = switch (agents.groupState(w, g)) {
            .waiting => .needs_you,
            .working => .working,
            .idle => null,
        };
        if (mark) |m| {
            draw.stateMark(m, right - z(T.end_mark) / 2, cy, z(T.end_mark), 0, p, p.sidebar, 0);
            right -= z(T.end_mark + 5);
        }
        var nb: [8]u8 = undefined;
        const n = std.fmt.bufPrint(&nb, "{d}", .{g.tabs.items.len}) catch "";
        const nw = draw.textWidth(n, fs, .medium);
        draw.textMid(n, right - nw, cy, nw + 2, fs, c, .medium);
        right -= nw + z(5);
    }
    draw.textMid(g.name, x, cy, @max(0, right - x) + 1, fs, c, .semibold);
}

// Mouse

const Hit = struct { i: usize, close: bool = false };

fn hitAt(d: *const Data, st: *const State, p: u.Point) ?Hit {
    const inside = struct {
        fn f(r: u.Rect, q: u.Point) bool {
            return q.x >= r.x and q.x < r.x + r.w and q.y >= r.y and q.y < r.y + r.h;
        }
    }.f;
    const s = &d.strip;
    const region = d.x0 + s.pins;
    if (p.x < d.x0 or p.x >= region + s.visible) return null;
    const pinned = p.x < region;
    for (if (pinned) 0 else s.npins..if (pinned) s.npins else d.n) |i| {
        const r = rectOf(d, st, i);
        if (!inside(r, p)) continue;
        const c = d.cells[i];
        // The close mark is centred 16 from the edge; the tab shows it under the pointer.
        const close = c.kind != .chip and c.kind != .pinned and @abs(p.x - (r.x + r.w - z(T.close_from_right))) <= z(look.sidebar.close_hit) / 2;
        return .{ .i = i, .close = close };
    }
    return null;
}

pub fn moved(w: *Win, p: u.Point, width: f64) void {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    const h = hitAt(&d, st, p);
    const c: ?sl.Cell = if (h) |x| d.cells[x.i] else null;
    const tab: ?ws.Id = if (c) |x| (if (x.kind != .chip) x.id else null) else null;
    const chip: ?ws.Id = if (c) |x| (if (x.kind == .chip) x.id else null) else null;
    if (tab == st.hover and chip == st.hover_chip) return;
    st.hover = tab;
    st.hover_chip = chip;
    redrawRow(w);
}

pub fn exited(w: *Win) void {
    w.title_state.strip.hover = null;
    w.title_state.strip.hover_chip = null;
}

/// True when the click was the strip's.
pub fn down(w: *Win, p: u.Point, width: f64, clicks: i64) bool {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    const h = hitAt(&d, st, p) orelse return false;
    const c = d.cells[h.i];
    const r = rectOf(&d, st, h.i);
    st.down = .{ .id = c.id, .chip = c.kind == .chip, .x = p.x, .grip = p.x - r.x, .close = h.close, .clicks = clicks };
    if (c.kind == .chip or h.close) return true;
    // Over a board a chat tab is not selected on press: the board stays shown to take it.
    st.down.?.held = isBoard(w, w.model.active) and !isBoard(w, c.id);
    if (c.id != w.model.active and !st.down.?.held) commands.selectTab(w, c.id);
    return true;
}

fn isBoard(w: *Win, id: ws.Id) bool {
    return if (w.model.tab(id)) |t| t.isBoard() else false;
}

fn dwellFired(ctx: ?*anyopaque) callconv(.c) void {
    const w = window.byUid(@intFromPtr(ctx)) orelse return;
    const st = &w.title_state.strip;
    // The timer of an earlier rest finds another count.
    if (st.rest_gen > 0) st.rest_gen -= 1;
    if (st.rest_gen > 0 or st.drag == null or st.rest == null) return;
    st.join = st.rest;
    redrawRow(w);
}

pub fn dragged(w: *Win, p: u.Point, width: f64) void {
    const st = &w.title_state.strip;
    const dn = st.down orelse return;
    if (dn.chip or dn.close) return;
    if (st.drag == null and @abs(p.x - dn.x) < z(look.sidebar.drag_threshold)) return;
    var d = compute(w, width);
    var i = d.find(false, dn.id) orelse return;
    const s = &d.strip;
    const pinned = i < s.npins;
    if (st.drag == null) st.drag = .{ .id = dn.id, .slot = i, .x = 0 };
    const dr = &st.drag.?;
    // Near an edge of a strip that scrolls, the strip moves on under the tab.
    if (!pinned) {
        const edge = z(T.top_fade);
        if (p.x < d.x0 + s.pins + edge) st.scroll -= z(8) else if (p.x > d.x0 + s.pins + s.visible - edge) st.scroll += z(8);
        st.scroll = std.math.clamp(st.scroll, 0, s.maxScroll());
        st.scroll_at = 0;
    }
    const off = if (pinned) 0 else st.scroll;
    dr.x = std.math.clamp(p.x - dn.grip - d.x0 + off, if (pinned) 0 else s.pins, @max(0, (if (pinned) s.pins - z(T.top_gap) else s.pins + s.content) - s.w[i]));
    const centre = dr.x + s.w[i] / 2;
    // Over the board it shows the ghost of where the tab would land; no grouping there.
    const over_board = dn.held and boardui.incomingHover(w, dn.id, w.title_view, p);
    var rest: ?ws.Id = null;
    if (!over_board and !pinned) for (s.npins..d.n) |k| {
        if (k == i or @abs(centre - s.mid(k)) > s.w[k] / 4) continue;
        const c = d.cells[k];
        // A chip takes a tab only while its group is folded; the tabs of an open group are there to drop between.
        if (c.kind != .chip or (if (w.model.group(c.id)) |g| g.folded else false)) rest = c.id;
    };
    if (rest != st.rest) {
        st.rest = rest;
        st.join = null;
        if (rest != null) {
            st.rest_gen += 1;
            u.onMainAfter(geometry.dwell_ms, @ptrFromInt(w.uid), dwellFired);
        }
    }
    // A tab that would join another one leaves the others where they are.
    const slot = if (st.join != null) dr.slot else s.slotFor(i, pinned, centre);
    if (slot != dr.slot) {
        dr.slot = slot;
        d = compute(w, width);
        i = d.find(false, dn.id) orelse return;
        track(w, &d, !overlay.reduceMotion());
    }
    redrawRow(w);
}

/// Esc while a tab is dragged: it goes back and nothing moves. False when no tab is dragged.
pub fn cancelDrag(w: *Win) bool {
    const st = &w.title_state.strip;
    if (st.drag == null) return false;
    if (st.down) |dn| if (dn.held) {
        _ = boardui.incomingClear(w);
    };
    st.down = null;
    endDrag(st);
    reveal(w);
    redrawRow(w);
    return true;
}

fn endDrag(st: *State) void {
    st.drag = null;
    st.rest = null;
    st.join = null;
}

pub fn up(w: *Win, p: u.Point, width: f64) void {
    const st = &w.title_state.strip;
    const dn = st.down orelse return;
    st.down = null;
    const d = compute(w, width);
    if (st.drag) |dr| {
        const join = st.join;
        const i = d.find(false, dr.id);
        // The tab glides from where it was let go into its slot; the others are already there.
        if (i) |k| if (!overlay.reduceMotion()) st.anim.seed(dr.id, dr.x - d.strip.x[k], u.nowMs());
        endDrag(st);
        startTicking(w);
        redrawRow(w);
        if (dn.held) {
            if (boardui.incomingDrop(w, dn.id, w.title_view, p)) return;
            _ = boardui.incomingClear(w);
        }
        if (join) |other| joinWith(w, dn.id, other) else if (i) |k| drop(w, &d, k, dr.x);
        if (dn.held) commands.selectTab(w, dn.id) else window.changed(w);
        return;
    }
    const h = hitAt(&d, st, p);
    const same = h != null and d.cells[h.?.i].id == dn.id and (d.cells[h.?.i].kind == .chip) == dn.chip;
    if (dn.chip) {
        const g = w.model.group(dn.id) orelse return;
        if (!same) return;
        if (dn.clicks >= 2) return sidebar.deferRename(w, true, dn.id);
        w.model.setFolded(dn.id, !g.folded);
        return window.changed(w);
    }
    if (dn.close) {
        if (same and h.?.close) commands.closeTabUser(w, dn.id);
        return;
    }
    if (dn.held) commands.selectTab(w, dn.id);
    if (dn.clicks >= 2) {
        // A preview is kept first, as a double click on it always did.
        w.model.keepOpen(dn.id);
        sidebar.deferRename(w, false, dn.id);
    }
}

/// The dragged tab rested on `other`: a tab makes or shares a group with it, a folded group takes it in.
fn joinWith(w: *Win, id: ws.Id, other: ws.Id) void {
    if (w.model.group(other)) |g| return w.model.moveTab(id, .{ .group = .{ .id = other, .index = g.tabs.items.len } }) catch {};
    const had = w.model.groupOf(other) != null;
    const gid = w.model.groupOnto(id, other) catch return;
    if (!had) sidebar.deferRename(w, true, gid);
}

/// Cell `k` of `d` is the slot the tab was dropped in. Its neighbours say where that is in the model: before the right one, which
/// puts it in the group of that tab, else after the left one.
fn drop(w: *Win, d: *const Data, k: usize, x: f64) void {
    const id = d.cells[k].id;
    const rowFor = struct {
        fn f(c: sl.Cell) ws.Row {
            return if (c.kind == .chip) .{ .header = c.id } else .{ .tab = c.id };
        }
    }.f;
    const pins = d.strip.npins;
    const right: ?sl.Cell = if (k + 1 < d.n and (k + 1 < pins) == (k < pins)) d.cells[k + 1] else null;
    const left: ?sl.Cell = if (k > 0 and (k - 1 < pins) == (k < pins)) d.cells[k - 1] else null;
    const inGroup = struct {
        fn f(win: *Win, c: ?sl.Cell) ?ws.Id {
            const cell = c orelse return null;
            return if (cell.kind == .chip) null else win.model.groupOf(cell.id);
        }
    }.f;
    var place: ws.Place = undefined;
    if (inGroup(w, right) != null) {
        place = w.model.dropPlace(&.{rowFor(right.?)}, 0, false);
    } else if (left) |l| {
        const gid = inGroup(w, l);
        // After the last tab of a group: a tab of that group stays in it unless it was pulled well past the end.
        const stays = gid != null and w.model.groupOf(id) != null and w.model.groupOf(id).? == gid.? and x < d.strip.x[k] + d.strip.w[k] / 4;
        place = if (gid != null and !stays) .{ .top = w.model.locate(l.id).?.item + 1 } else w.model.dropPlace(&.{rowFor(l)}, 0, true);
    } else if (right) |r| place = w.model.dropPlace(&.{rowFor(r)}, 0, false) else return;
    w.model.moveTab(id, place) catch {};
}

pub fn middleUp(w: *Win, p: u.Point, width: f64) void {
    const d = compute(w, width);
    const h = hitAt(&d, &w.title_state.strip, p) orelse return;
    if (d.cells[h.i].kind != .chip) commands.closeTabUser(w, d.cells[h.i].id);
}

pub fn rightDown(w: *Win, p: u.Point, width: f64) bool {
    const d = compute(w, width);
    const h = hitAt(&d, &w.title_state.strip, p) orelse return false;
    sidebar.menuAt(w, w.title_view, p, d.cells[h.i].kind == .chip, d.cells[h.i].id);
    return true;
}

pub fn scroll(w: *Win, p: u.Point, dx: f64, dy: f64, width: f64) void {
    const d = compute(w, width);
    if (!d.strip.overflows() or p.x < d.x0 or p.x >= d.x0 + d.strip.pins + d.strip.visible) return;
    const st = &w.title_state.strip;
    st.scroll = std.math.clamp(scrollNow(st) - (if (@abs(dx) > @abs(dy)) dx else dy), 0, d.strip.maxScroll());
    st.scroll_at = 0;
    if (w.side_state.editing != null) rename.finish(w, true);
    redrawRow(w);
}

/// The id under `p`, for the tooltip.
pub fn at(w: *Win, p: u.Point, width: f64) ?struct { id: ws.Id, chip: bool, close: bool } {
    const d = compute(w, width);
    const h = hitAt(&d, &w.title_state.strip, p) orelse return null;
    return .{ .id = d.cells[h.i].id, .chip = d.cells[h.i].kind == .chip, .close = h.close };
}

/// The strip's tabs and chips for VoiceOver, in the order they stand.
pub fn axSpecs(a: std.mem.Allocator, w: *Win, width: f64, out: *std.ArrayList(a11y.Spec)) !void {
    const d = compute(w, width);
    const st = &w.title_state.strip;
    for (0..d.n) |i| {
        const c = d.cells[i];
        const lb = try a.alloc(u8, 240);
        const r = rectOf(&d, st, i);
        if (c.kind == .chip) {
            const g = w.model.group(c.id) orelse continue;
            try out.append(a, .{ .role = a11y.roles.button, .label = a11y_text.groupLabel(lb, g.name, g.tabs.items.len, g.folded, agents.groupWorking(w, g)), .rect = r, .ident = try std.fmt.allocPrint(a, "title:{d}:g{d}", .{ w.uid, c.id }) });
        } else try out.append(a, .{ .role = a11y.roles.button, .label = sidebar.axTab(w, c.id, lb), .rect = r, .selected = c.open, .ident = try std.fmt.allocPrint(a, "title:{d}:t{d}", .{ w.uid, c.id }) });
    }
}
