//! Board layout decisions that need no AppKit (Kore `Board/BoardLayout.swift`, `BoardView.swift`): the
//! density of a tile from its size, where a header drag would drop, how a divider snaps, and what the
//! keyboard does to a boundary. Rectangles are top-down, as `panes.layout` gives them.
const std = @import("std");
const look = @import("../ui/look.zig");
const panes = @import("panes.zig");
const Rect = panes.Rect;
const Side = panes.Side;
const Id = panes.Id;
const B = look.board;

fn z(v: f64) f64 {
    return look.z(v);
}

pub const Density = enum { chip, card, full };

/// Under `chip_below` tall a chip; at least `full_w` by `full_h` the full tile; else a card.
pub fn densityOf(w: f64, h: f64) Density {
    if (h < z(B.chip_below)) return .chip;
    if (w >= z(B.full_w) and h >= z(B.full_h)) return .full;
    return .card;
}

pub fn stepDensity(d: Density, up: bool) Density {
    const i: i32 = @intFromEnum(d) + (if (up) @as(i32, 1) else -1);
    return @enumFromInt(std.math.clamp(i, 0, 2));
}

// Drops

pub const Zone = struct { drop: panes.Drop, rect: Rect };

/// A tile's side a point is nearest, or null in its middle. A chip splits only sideways.
pub fn sideOf(px: f64, py: f64, r: Rect) ?Side {
    const across = r.w * B.drop_edge;
    const down = @max(r.h * B.drop_edge, @min(z(B.drop_band), r.h / 2));
    const left = px - r.x;
    const right = r.x + r.w - px;
    const top = py - r.y;
    const bottom = r.y + r.h - py;
    if (densityOf(r.w, r.h) == .chip) return if (left < across) .left else if (right < across) .right else null;
    if (left >= across and right >= across and top >= down and bottom >= down) return null;
    const c = [_]struct { s: Side, v: f64 }{
        .{ .s = .left, .v = left / across },
        .{ .s = .right, .v = right / across },
        .{ .s = .up, .v = top / down },
        .{ .s = .down, .v = bottom / down },
    };
    var best = c[0];
    for (c[1..]) |x| if (x.v < best.v) {
        best = x;
    };
    return best.s;
}

fn inRect(r: Rect, x: f64, y: f64) bool {
    return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h;
}

/// Where a tile dropped at (px, py) in an area of `aw` by `ah` lands, and the zone that lights: the tab's
/// left, right and bottom edge make a new section; a tile's ring splits it, its middle swaps; elsewhere
/// in a section, into it. Null over the tile being moved.
pub fn dropAt(px: f64, py: f64, aw: f64, ah: f64, tiles: []const panes.Placed, secs: []const panes.SectionRect, moving: Id) ?Zone {
    const e = z(B.tab_edge);
    if (px < e) return .{ .drop = .{ .new_section = .left }, .rect = .{ .x = 0, .y = 0, .w = e, .h = ah } };
    if (px > aw - e) return .{ .drop = .{ .new_section = .right }, .rect = .{ .x = aw - e, .y = 0, .w = e, .h = ah } };
    if (py > ah - e) return .{ .drop = .{ .new_section = .down }, .rect = .{ .x = 0, .y = ah - e, .w = aw, .h = e } };
    for (tiles) |t| {
        const r = t.rect;
        if (!inRect(r, px, py)) continue;
        if (t.pane == moving) return null;
        const half_w = r.w / 2;
        const half_h = r.h / 2;
        if (sideOf(px, py, r)) |s| return switch (s) {
            .left => .{ .drop = .{ .beside = .{ .pane = t.pane, .side = .left } }, .rect = .{ .x = r.x, .y = r.y, .w = half_w, .h = r.h } },
            .right => .{ .drop = .{ .beside = .{ .pane = t.pane, .side = .right } }, .rect = .{ .x = r.x + half_w, .y = r.y, .w = half_w, .h = r.h } },
            .up => .{ .drop = .{ .beside = .{ .pane = t.pane, .side = .up } }, .rect = .{ .x = r.x, .y = r.y, .w = r.w, .h = half_h } },
            .down => .{ .drop = .{ .beside = .{ .pane = t.pane, .side = .down } }, .rect = .{ .x = r.x, .y = r.y + half_h, .w = r.w, .h = half_h } },
        };
        return .{ .drop = .{ .swap = t.pane }, .rect = r };
    }
    for (secs) |s| if (inRect(s.rect, px, py)) return .{ .drop = .{ .into = s.id }, .rect = s.rect };
    return null;
}

// Snapping

pub const Snap = enum { none, half, third, two_thirds, card, full, line, chip };
pub const Snapped = struct { ratio: f64, kind: Snap, pin: panes.Pin = .none };

fn axisLen(d: panes.Divider) f64 {
    return (if (d.dir == .vertical) d.area.h else d.area.w) - look.split.gap;
}

fn axisStart(d: panes.Divider) f64 {
    return if (d.dir == .vertical) d.area.y else d.area.x;
}

/// The least and most length side a of a divider can have.
fn limits(d: panes.Divider) struct { low: f64, high: f64 } {
    const pair = axisLen(d);
    const low = z(if (d.dir == .vertical) B.chip else B.tile_min_w);
    return .{ .low = low, .high = pair - low };
}

/// Side a's length now.
pub fn currentLen(d: panes.Divider) f64 {
    return if (d.dir == .vertical) d.line.y - d.area.y else d.line.x - d.area.x;
}

/// The ratio for a wanted length of side a. Unless `free` (⌘ held) it is pulled within `snap_pull` to a
/// density step of either side, to a half, third or two thirds, or to `lines` (the other dividers' middles on the
/// same axis); and a flat side under `chip_below` tall snaps to a chip.
pub fn snapRatio(d: panes.Divider, want: f64, lines: []const f64, free: bool) Snapped {
    const gap = look.split.gap;
    const vertical = d.dir == .vertical;
    const pair = axisLen(d);
    const lim = limits(d);
    if (lim.high < lim.low or pair <= 0) return .{ .ratio = 0.5, .kind = .none };
    var a = std.math.clamp(want, lim.low, lim.high);
    var kind: Snap = .none;
    var pin: panes.Pin = .none;
    if (!free) {
        var cands: [16]struct { len: f64, kind: Snap } = undefined;
        var n: usize = 0;
        const add = struct {
            fn f(c: anytype, k: *usize, len: f64, kd: Snap) void {
                c[k.*] = .{ .len = len, .kind = kd };
                k.* += 1;
            }
        }.f;
        add(&cands, &n, pair / 2, .half);
        add(&cands, &n, pair / 3, .third);
        add(&cands, &n, pair * 2 / 3, .two_thirds);
        if (vertical) {
            add(&cands, &n, z(B.card), .card);
            add(&cands, &n, pair - z(B.card), .card);
            add(&cands, &n, z(B.full_h), .full);
            add(&cands, &n, pair - z(B.full_h), .full);
        } else {
            add(&cands, &n, z(B.full_w), .full);
            add(&cands, &n, pair - z(B.full_w), .full);
        }
        for (lines) |l| {
            if (n == cands.len) break;
            if (@abs(l - (d.line.x + gap / 2)) < 0.5 and !vertical) continue;
            if (@abs(l - (d.line.y + gap / 2)) < 0.5 and vertical) continue;
            add(&cands, &n, l - axisStart(d) - gap / 2, .line);
        }
        var best: ?usize = null;
        for (cands[0..n], 0..) |c, i| {
            if (c.len < lim.low or c.len > lim.high) continue;
            if (best == null or @abs(c.len - a) < @abs(cands[best.?].len - a)) best = i;
        }
        if (best) |i| if (@abs(cands[i].len - a) <= z(B.snap_pull)) {
            a = cands[i].len;
            kind = cands[i].kind;
        };
    }
    if (vertical and d.node.* == .split and !panes.Tree.holdsSections(d.node)) {
        const s = d.node.split;
        if (panes.Tree.isFlat(s.a) and a < z(B.chip_below) and z(B.chip) >= lim.low) {
            a = z(B.chip);
            kind = .chip;
            pin = .a;
        } else if (panes.Tree.isFlat(s.b) and pair - a < z(B.chip_below) and pair - z(B.chip) <= lim.high) {
            a = pair - z(B.chip);
            kind = .chip;
            pin = .b;
        }
    }
    return .{ .ratio = a / pair, .kind = kind, .pin = pin };
}

/// Double click on a divider: both sides equal, as far as their least lengths let them.
pub fn evenRatio(d: panes.Divider) f64 {
    const pair = axisLen(d);
    const lim = limits(d);
    if (lim.high < lim.low) return 0.5;
    return std.math.clamp(pair / 2, lim.low, lim.high) / pair;
}

/// The middles of every divider of `dir` other than `skip`, along their axis.
pub fn linesOf(divs: []const panes.Divider, dir: panes.Dir, skip: ?usize, out: []f64) []f64 {
    var n: usize = 0;
    for (divs, 0..) |d, i| {
        if (d.dir != dir or (skip != null and skip.? == i) or n == out.len) continue;
        out[n] = if (dir == .vertical) d.line.y + d.line.h / 2 else d.line.x + d.line.w / 2;
        n += 1;
    }
    return out[0..n];
}

// Keyboard

pub const Change = struct { idx: usize, ratio: f64, kind: Snap = .none, pin: panes.Pin = .none };

/// The divider on `side` of a rectangle (a tile, or with `sections` a section) that spans its middle.
pub fn dividerAt(divs: []const panes.Divider, r: Rect, side: Side, sections: bool) ?usize {
    const tol = look.split.gap + 1;
    const mx = r.x + r.w / 2;
    const my = r.y + r.h / 2;
    for (divs, 0..) |d, i| {
        if (panes.Tree.holdsSections(d.node) != sections) continue;
        const l = d.line;
        const near = switch (side) {
            .left => d.dir == .horizontal and my >= d.area.y and my <= d.area.y + d.area.h and @abs(l.x + l.w - r.x) < tol,
            .right => d.dir == .horizontal and my >= d.area.y and my <= d.area.y + d.area.h and @abs(l.x - (r.x + r.w)) < tol,
            .up => d.dir == .vertical and mx >= d.area.x and mx <= d.area.x + d.area.w and @abs(l.y + l.h - r.y) < tol,
            .down => d.dir == .vertical and mx >= d.area.x and mx <= d.area.x + d.area.w and @abs(l.y - (r.y + r.h)) < tol,
        };
        if (near) return i;
    }
    return null;
}

/// ⌃⌘ arrows: the boundary of `r` on `side` moves `key_step` that way, to a snap point when one is nearer.
pub fn keyBoundary(divs: []const panes.Divider, r: Rect, side: Side, sections: bool) ?Change {
    const i = dividerAt(divs, r, side, sections) orelse return null;
    const d = divs[i];
    const sign: f64 = if (side == .right or side == .down) 1 else -1;
    var buf: [32]f64 = undefined;
    const lines = linesOf(divs, d.dir, i, &buf);
    const s = snapRatio(d, currentLen(d) + sign * z(B.key_step), lines, false);
    return .{ .idx = i, .ratio = s.ratio, .kind = s.kind, .pin = s.pin };
}

/// Resizes a tile to `to` along the nearest split that holds it (⌃⌘= and ⌃⌘−, a double click on a header).
/// A chip pins its column's height; a card or full tile takes the length it needs from its sibling.
/// shortcut: the other side gives the room by ratio; Kore picks the sibling with most to give.
pub fn densityChange(divs: []const panes.Divider, r: Rect, to: Density) ?Change {
    const cx = r.x + r.w / 2;
    const cy = r.y + r.h / 2;
    const from = densityOf(r.w, r.h);
    if (from == to) return null;
    var best: ?usize = null;
    for (divs, 0..) |d, i| {
        if (panes.Tree.holdsSections(d.node)) continue;
        if (cx < d.area.x or cx > d.area.x + d.area.w or cy < d.area.y or cy > d.area.y + d.area.h) continue;
        if ((to == .chip or from == .chip) and d.dir != .vertical) continue;
        if (best == null or d.area.w * d.area.h < divs[best.?].area.w * divs[best.?].area.h) best = i;
    }
    const i = best orelse return null;
    const d = divs[i];
    const vertical = d.dir == .vertical;
    const pair = axisLen(d);
    const in_a = if (vertical) cy < d.line.y else cx < d.line.x;
    const cur = if (in_a) currentLen(d) else pair - currentLen(d);
    const want: f64 = switch (to) {
        .chip => z(B.chip),
        .full => z(if (vertical) B.full_h else B.full_w),
        .card => if (vertical) z(B.card) else @min(cur, z(B.full_w) - 1),
    };
    if (@abs(want - cur) < 0.5) return null;
    const lim = limits(d);
    const a = std.math.clamp(if (in_a) want else pair - want, lim.low, lim.high);
    if (@abs(a - currentLen(d)) < 0.5) return null;
    return .{ .idx = i, .ratio = a / pair, .pin = if (to != .chip) .none else if (in_a) .a else .b };
}

/// Sets a divider's ratio the way a snap or a key step chose it: a chip stays pinned at its height.
pub fn apply(node: *panes.Node, ratio: f64, pin: panes.Pin) void {
    if (pin == .none) panes.Tree.setRatioFree(node, ratio) else panes.Tree.setPin(node, pin, ratio);
}

// Snap labels

/// The small accent label a dragged divider shows (Kore `SnapTicks`): on a tile divider what the side it shrinks
/// turns into (Full, Card, Chip) with the share it pulled to; between sections the snap alone.
pub const Tick = struct {
    buf: [40]u8 = undefined,
    len: usize = 0,
    /// Its middle, top-down in the board's coordinates.
    x: f64 = 0,
    y: f64 = 0,

    pub fn text(self: *const Tick) []const u8 {
        return self.buf[0..self.len];
    }
};

pub fn densityName(d: Density) []const u8 {
    return switch (d) {
        .chip => "Chip",
        .card => "Card",
        .full => "Full",
    };
}

fn shareName(k: Snap) ?[]const u8 {
    return switch (k) {
        .half => "½",
        .third => "⅓",
        .two_thirds => "⅔",
        else => null,
    };
}

/// `a` is side a's length now, `start_a` what it was when the drag began; `tile` is false for a divider between sections.
pub fn snapTick(d: panes.Divider, tile: bool, a: f64, start_a: f64, kind: Snap) ?Tick {
    const pair = axisLen(d);
    var t = Tick{};
    const vertical = d.dir == .vertical;
    var label: ?[]const u8 = null;
    var tmp: [40]u8 = undefined;
    if (!tile) {
        label = switch (kind) {
            .chip => "Chip",
            .card => "Card",
            .full => "Full",
            else => shareName(kind),
        };
    } else {
        const side_len = if (a < start_a) a else pair - a;
        const cross = if (vertical) d.area.w else d.area.h;
        const dens = if (vertical) densityOf(cross, side_len) else densityOf(side_len, cross);
        const share = shareName(kind);
        label = if (share) |sh| (std.fmt.bufPrint(&tmp, "{s} · {s}", .{ densityName(dens), sh }) catch null) else densityName(dens);
    }
    const l = label orelse return null;
    @memcpy(t.buf[0..l.len], l);
    t.len = l.len;
    if (vertical) {
        t.x = d.area.x + d.area.w - z(look.space.xxxl) * 2;
        t.y = d.line.y + d.line.h / 2;
    } else {
        t.x = d.line.x + d.line.w / 2;
        t.y = d.area.y + d.area.h - z(look.space.xxxl);
    }
    return t;
}

// Room pull

/// A grip pulled (Kore `RoomPull`): the edge on the side it is pulled toward follows the pointer, the other stays,
/// and the room between becomes a slot once it is at least a tile's least along the axis.
pub const Room = struct {
    forward: bool,
    /// The pull in points, as far as the side that gives can give.
    delta: f64,
    room: f64,
    opens: bool,
    /// The room's rectangle, between the gaps either side of it.
    rect: Rect,
    /// The share of the part that holds the slot which the slot takes (for `Tree.openSlot`).
    ratio: f64,
};

pub fn roomPull(d: panes.Divider, delta_in: f64) Room {
    const gap = look.split.gap;
    const vertical = d.dir == .vertical;
    const pair = axisLen(d);
    const la = currentLen(d);
    const lb = pair - la;
    const lim = limits(d);
    const forward = delta_in > 0;
    const side_len = if (forward) lb else la;
    const give = @max(0, side_len - lim.low);
    const dist = @min(@abs(delta_in), give);
    const room = @max(0, dist - gap);
    const least = lim.low;
    const start = axisStart(d);
    // Where the giving side starts along the axis.
    const side_start = if (forward) start + la + gap else start;
    const from = if (forward) side_start else side_start + side_len - dist + gap;
    const rect: Rect = if (vertical)
        .{ .x = d.area.x, .y = from, .w = d.area.w, .h = room }
    else
        .{ .x = from, .y = d.area.y, .w = room, .h = d.area.h };
    const part = side_len;
    const ratio = if (part - gap > 0) room / (part - gap) else 0.5;
    // Backward: the slot is last in a's part, whose old side is what is left of it.
    const r2 = if (forward) ratio else if (part - gap > 0) (part - dist) / (part - gap) else 0.5;
    return .{ .forward = forward, .delta = if (forward) dist else -dist, .room = room, .opens = room >= least, .rect = rect, .ratio = r2 };
}

// Drop ghost

/// What a drop would make (Kore `Board.preview`): where the moved tile would be, and the tile it lands on with its place after.
pub const Preview = struct { incoming: Rect, target: ?Id = null, target_place: ?Rect = null };

const ghost_id: Id = std.math.maxInt(Id) - 2;

/// Solves the board as the drop would leave it, on a copy. `moving` null: a tile that is not on the board yet (a
/// strip tab); `area` is the board's size. Null when the drop would change nothing.
pub fn preview(t: *const panes.Tree, drop: panes.Drop, moving: ?Id, area: Rect) ?Preview {
    var c = t.clone() catch return null;
    defer c.deinit();
    const id = moving orelse ghost_id;
    if (moving == null) {
        const sec = c.sectionForDrop(drop) orelse return null;
        const n = c.gpa.create(panes.Node) catch return null;
        n.* = .{ .leaf = .{ .id = id, .kind = .terminal } };
        c.graft(sec, n, .horizontal) catch {
            c.gpa.destroy(n);
            return null;
        };
    }
    const target: ?Id = switch (drop) {
        .beside => |b| b.pane,
        .swap => |o| if (t.find(o)) |p| (if (p.kind == .slot) null else o) else null,
        else => null,
    };
    const moved = c.moveLeaf(id, drop, ghost_id + 1, ghost_id + 2, "") catch return null;
    if (!moved) return null;
    var placed: std.ArrayList(panes.Placed) = .empty;
    defer placed.deinit(c.gpa);
    var divs: std.ArrayList(panes.Divider) = .empty;
    defer divs.deinit(c.gpa);
    var secs: std.ArrayList(panes.SectionRect) = .empty;
    defer secs.deinit(c.gpa);
    c.layoutBoard(area, &placed, &divs, &secs) catch return null;
    var out = Preview{ .incoming = undefined };
    var have = false;
    for (placed.items) |pl| {
        if (pl.pane == id) {
            out.incoming = pl.rect;
            have = true;
        } else if (target != null and pl.pane == target.?) {
            out.target = target;
            out.target_place = pl.rect;
        }
    }
    return if (have) out else null;
}

// Tests

fn divTest(gpa: std.mem.Allocator, t: *panes.Tree, w: f64, h: f64) !struct { list: std.ArrayList(panes.Divider), placed: std.ArrayList(panes.Placed), secs: std.ArrayList(panes.SectionRect) } {
    var placed: std.ArrayList(panes.Placed) = .empty;
    var divs: std.ArrayList(panes.Divider) = .empty;
    var secs: std.ArrayList(panes.SectionRect) = .empty;
    try t.layoutBoard(.{ .x = 0, .y = 0, .w = w, .h = h }, &placed, &divs, &secs);
    _ = gpa;
    return .{ .list = divs, .placed = placed, .secs = secs };
}

/// Whether `inner`'s centre lies in `outer`: a tile belongs to the section that holds its centre (the header's count).
pub fn centreIn(outer: panes.Rect, inner: panes.Rect) bool {
    const cx = inner.x + inner.w / 2;
    const cy = inner.y + inner.h / 2;
    return cx >= outer.x and cx < outer.x + outer.w and cy >= outer.y and cy < outer.y + outer.h;
}

test "a tile belongs to the section holding its centre" {
    const sec = panes.Rect{ .x = 0, .y = 0, .w = 100, .h = 100 };
    try std.testing.expect(centreIn(sec, .{ .x = 8, .y = 36, .w = 40, .h = 40 }));
    try std.testing.expect(!centreIn(sec, .{ .x = 100, .y = 0, .w = 40, .h = 40 })); // centre at 120
    try std.testing.expect(!centreIn(sec, .{ .x = 90, .y = 90, .w = 40, .h = 40 })); // centre at 110
}

test "density follows the tile's size" {
    try std.testing.expectEqual(Density.chip, densityOf(800, 40));
    try std.testing.expectEqual(Density.card, densityOf(300, 200));
    try std.testing.expectEqual(Density.card, densityOf(800, 120));
    try std.testing.expectEqual(Density.full, densityOf(420, 300));
    try std.testing.expectEqual(Density.full, stepDensity(.card, true));
    try std.testing.expectEqual(Density.chip, stepDensity(.chip, false));
}

test "a drop reads the edge, the ring, the middle and the section" {
    const tiles = [_]panes.Placed{
        .{ .pane = 1, .rect = .{ .x = 10, .y = 40, .w = 400, .h = 300 } },
        .{ .pane = 2, .rect = .{ .x = 420, .y = 40, .w = 300, .h = 300 } },
    };
    const secs = [_]panes.SectionRect{.{ .id = 9, .rect = .{ .x = 0, .y = 0, .w = 800, .h = 400 } }};
    // the left edge makes a section
    try std.testing.expectEqual(panes.Side.left, dropAt(3, 100, 800, 400, &tiles, &secs, 2).?.drop.new_section);
    // a tile's middle swaps, its right ring splits on the right
    try std.testing.expectEqual(@as(Id, 1), dropAt(200, 200, 800, 400, &tiles, &secs, 2).?.drop.swap);
    const rs = dropAt(400, 200, 800, 400, &tiles, &secs, 2).?.drop.beside;
    try std.testing.expectEqual(panes.Side.right, rs.side);
    // over the tile being moved: nothing
    try std.testing.expect(dropAt(500, 200, 800, 400, &tiles, &secs, 2) == null);
    // between tiles, inside the section: into it
    try std.testing.expectEqual(@as(Id, 9), dropAt(415, 100, 800, 400, &tiles, &secs, 2).?.drop.into);
    // top and bottom bands are as easy to hit as the sides
    try std.testing.expectEqual(panes.Side.up, sideOf(200, 45, tiles[0].rect).?);
    // a chip splits only sideways
    try std.testing.expect(sideOf(200, 45, .{ .x = 10, .y = 40, .w = 400, .h = 30 }) == null);
}

test "a divider snaps to a half, to a card, and a flat side to a chip" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .vertical, .{ .id = 2, .kind = .slot }, false);
    var r = try divTest(gpa, &t, 800, 1000);
    defer r.list.deinit(gpa);
    defer r.placed.deinit(gpa);
    defer r.secs.deinit(gpa);
    const d = r.list.items[0];
    const pair = axisLen(d);
    const half = snapRatio(d, pair / 2 - 3, &.{}, false);
    try std.testing.expectEqual(Snap.half, half.kind);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), half.ratio, 0.001);
    const free = snapRatio(d, pair / 2 - 3, &.{}, true);
    try std.testing.expectEqual(Snap.none, free.kind);
    const card = snapRatio(d, 100, &.{}, false);
    try std.testing.expectEqual(Snap.card, card.kind);
    const chip = snapRatio(d, 40, &.{}, false);
    try std.testing.expectEqual(Snap.chip, chip.kind);
    try std.testing.expectApproxEqAbs(@as(f64, 30), chip.ratio * pair, 0.01);
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), evenRatio(d), 0.001);
}

test "the keyboard moves a boundary and a density step resizes a tile" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .slot }, false);
    var r = try divTest(gpa, &t, 1000, 600);
    defer r.list.deinit(gpa);
    defer r.placed.deinit(gpa);
    defer r.secs.deinit(gpa);
    const left = r.placed.items[0].rect;
    const c = keyBoundary(r.list.items, left, .right, false).?;
    try std.testing.expect(c.ratio > 0.45 and c.ratio < 0.56);
    // the left tile has no boundary on its left inside the section
    try std.testing.expect(keyBoundary(r.list.items, left, .left, false) == null);
    // both tiles are about 490 by 560: already full, so a step to full changes nothing
    try std.testing.expect(densityChange(r.list.items, left, .full) == null);
    // a card is the same width but must be under full: its width goes just under 420
    const card = densityChange(r.list.items, left, .card).?;
    try std.testing.expect(card.ratio < 0.5 and card.ratio > 0.35);
    // a chip needs a vertical split: there is none here
    try std.testing.expect(densityChange(r.list.items, left, .chip) == null);
}

test "a pulled room opens a slot once it is a tile's least" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .slot }, false);
    var r = try divTest(gpa, &t, 1000, 600);
    defer r.list.deinit(gpa);
    defer r.placed.deinit(gpa);
    defer r.secs.deinit(gpa);
    const d = r.list.items[0];
    const small = roomPull(d, 60);
    try std.testing.expect(!small.opens and small.forward);
    const big = roomPull(d, 200);
    try std.testing.expect(big.opens);
    try std.testing.expectApproxEqAbs(@as(f64, 199), big.room, 0.01);
    try std.testing.expectApproxEqAbs(d.line.x + d.line.w, big.rect.x, 0.01);
    // pulled back the other way the room sits against a's far end
    const back = roomPull(d, -200);
    try std.testing.expect(!back.forward and back.opens);
    try std.testing.expectApproxEqAbs(d.line.x - 200 + 1, back.rect.x, 0.01);
    // the side that gives can only give down to its least
    const huge = roomPull(d, 5000);
    try std.testing.expectApproxEqAbs(axisLen(d) - currentLen(d) - z(B.tile_min_w), huge.delta, 0.01);
}

test "the snap label names the side that shrinks and the share" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .vertical, .{ .id = 2, .kind = .slot }, false);
    var r = try divTest(gpa, &t, 800, 1000);
    defer r.list.deinit(gpa);
    defer r.placed.deinit(gpa);
    defer r.secs.deinit(gpa);
    const d = r.list.items[0];
    const pair = axisLen(d);
    const tick = snapTick(d, true, pair / 2, pair / 2 + 40, .half).?;
    try std.testing.expectEqualStrings("Full · ½", tick.text());
    const chip = snapTick(d, true, 30, 300, .chip).?;
    try std.testing.expectEqualStrings("Chip", chip.text());
    try std.testing.expect(snapTick(d, false, pair / 2, pair / 2, .none) == null);
}

test "a drop's preview solves the board as it would be" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .terminal });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .terminal }, false);
    const area = Rect{ .x = 0, .y = 0, .w = 1000, .h = 600 };
    // tile 2 dropped on the left of tile 1: it comes first, tile 1 is the target
    const p = preview(&t, .{ .beside = .{ .pane = 1, .side = .up } }, 2, area).?;
    try std.testing.expectEqual(@as(?Id, 1), p.target);
    try std.testing.expect(p.incoming.y < p.target_place.?.y);
    // a tab that is not on the board yet
    const q = preview(&t, .{ .beside = .{ .pane = 1, .side = .right } }, null, area).?;
    try std.testing.expect(q.incoming.w > 0 and q.target_place != null);
    // nothing changes for a drop on itself
    try std.testing.expect(preview(&t, .{ .swap = 2 }, 2, area) == null);
}
