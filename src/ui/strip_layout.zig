//! The arithmetic of the tab strip on top. Pinned tabs come first as bare tiles and never scroll. The others share the room between
//! their least and their greatest width (`look.tab`), the open one is never narrower than its own least width, and a shell takes
//! less than an agent. When the least widths do not fit, the strip scrolls. A group has a chip before its tabs. Everything is a
//! function of the width, so a scroll or a hover measures nothing. No drawing.
//! shortcut: at most `max_cells` tabs and chips are laid out; size the arrays from the count if it is ever reached.
const std = @import("std");
const look = @import("look.zig");
const T = look.tab;
const z = look.z;

pub const max_cells = 1024;

pub const Kind = enum { pinned, tab, shell, chip };

pub const Cell = struct {
    id: u64,
    kind: Kind,
    open: bool = false,
    /// The width of a chip, or of the tab that is being renamed; 0 lets the strip decide.
    fixed: f64 = 0,

    /// Least and greatest width, and the part of the common width it takes in between.
    fn limits(c: Cell) struct { min: f64, max: f64, share: f64 } {
        if (c.fixed > 0) return .{ .min = c.fixed, .max = c.fixed, .share = 1 };
        if (c.kind == .pinned) return .{ .min = z(T.top_pinned), .max = z(T.top_pinned), .share = 1 };
        if (c.open) return .{ .min = z(T.top_open_min), .max = z(T.top_max), .share = 1 };
        if (c.kind == .shell) return .{ .min = z(T.top_shell_min), .max = z(T.top_max), .share = 0.6 };
        return .{ .min = z(T.top_min), .max = z(T.top_max), .share = 1 };
    }

    fn at(c: Cell, common: f64) f64 {
        const l = c.limits();
        return std.math.clamp(common * l.share, l.min, l.max);
    }
};

pub const Strip = struct {
    n: usize = 0,
    x: [max_cells]f64 = undefined,
    w: [max_cells]f64 = undefined,
    /// How many cells are pinned (they are the first ones), and the width they keep at the left, with the gap after them.
    npins: usize = 0,
    pins: f64 = 0,
    /// The width of the part that scrolls, and how much of it shows.
    content: f64 = 0,
    visible: f64 = 0,

    /// `cells`: the pinned tabs first. A cell's `x` counts from the strip's left edge, before any scrolling.
    pub fn init(cells: []const Cell, room: f64) Strip {
        var s = Strip{ .n = @min(cells.len, max_cells) };
        const cs = cells[0..s.n];
        while (s.npins < s.n and cs[s.npins].kind == .pinned) s.npins += 1;
        const gap = z(T.top_gap);
        for (cs[0..s.npins]) |c| s.pins += @floor(c.at(0)) + gap; // as wide as the cells below
        const free = @max(0, room - s.pins);
        // The common width that fills the room: the sum grows with it, so halving the interval finds it.
        var lo: f64 = 0;
        var hi: f64 = z(T.top_max);
        if (total(cs[s.npins..], hi) > free) {
            for (0..24) |_| {
                const half = (lo + hi) / 2;
                if (total(cs[s.npins..], half) > free) hi = half else lo = half;
            }
        } else lo = hi;
        var x: f64 = 0;
        for (cs, 0..) |c, i| {
            s.x[i] = x;
            s.w[i] = @floor(c.at(lo));
            x += s.w[i] + gap;
        }
        s.content = if (s.n > s.npins) @max(0, x - gap - s.pins) else 0;
        s.visible = @min(s.content, free);
        return s;
    }

    fn total(cells: []const Cell, common: f64) f64 {
        var sum: f64 = 0;
        for (cells) |c| sum += @floor(c.at(common)) + z(T.top_gap);
        return sum - (if (cells.len > 0) z(T.top_gap) else 0);
    }

    pub fn overflows(s: *const Strip) bool {
        return s.content > s.visible + 0.5;
    }

    pub fn maxScroll(s: *const Strip) f64 {
        return @max(0, s.content - s.visible);
    }

    pub fn mid(s: *const Strip, i: usize) f64 {
        return s.x[i] + s.w[i] / 2;
    }

    /// The scroll position that shows cell `i` whole and clear of the soft edges; `at` when it shows already.
    pub fn reveal(s: *const Strip, i: usize, at: f64) f64 {
        if (i < s.npins or i >= s.n) return std.math.clamp(at, 0, s.maxScroll());
        const fade = z(T.top_fade);
        const left = s.x[i] - s.pins;
        var to = at;
        if (left + s.w[i] + fade > to + s.visible) to = left + s.w[i] + fade - s.visible;
        if (left - fade < to) to = left - fade;
        return std.math.clamp(to, 0, s.maxScroll());
    }

    /// Where a dragged cell goes: before the cell that this returns, counted without the dragged one. `centre` is the middle of
    /// the dragged tab. The cells are laid out with the slot of the dragged one at `from`, so a cell that has made room is farther
    /// away and the slot does not flicker. A pinned tab stays among the pinned ones, and no other tab gets there.
    pub fn slotFor(s: *const Strip, from: usize, pinned: bool, centre: f64) usize {
        var k: usize = 0;
        for (0..s.n) |i| if (i != from and s.mid(i) < centre) {
            k += 1;
        };
        const others = s.npins - @as(usize, if (pinned) 1 else 0);
        return if (pinned) @min(k, others) else @max(k, others);
    }
};

const e = std.testing.expectEqual;

test "wide enough: tabs stop at their greatest width and the strip ends after the last" {
    const s = Strip.init(&.{ .{ .id = 1, .kind = .tab, .open = true }, .{ .id = 2, .kind = .tab } }, 1000);
    try e(@as(f64, 210), s.w[0]);
    try e(@as(f64, 214), s.x[1]);
    try e(@as(f64, 424), s.visible);
    try std.testing.expect(!s.overflows());
}

test "tabs share the room, a shell takes less, the open tab keeps its least width" {
    const cells = [_]Cell{ .{ .id = 1, .kind = .tab }, .{ .id = 2, .kind = .tab, .open = true }, .{ .id = 3, .kind = .shell }, .{ .id = 4, .kind = .tab } };
    const s = Strip.init(&cells, 560);
    try std.testing.expect(!s.overflows() and s.content <= 560 and s.content > 550);
    try std.testing.expect(s.w[1] >= 176 and s.w[2] < s.w[0]);
    try e(s.w[0], s.w[3]);
}

test "too narrow: least widths, and the open tab is scrolled into view clear of the fade" {
    var cells: [10]Cell = undefined;
    for (&cells, 0..) |*c, i| c.* = .{ .id = i, .kind = .tab, .open = i == 9 };
    const s = Strip.init(&cells, 500);
    try std.testing.expect(s.overflows());
    try e(@as(f64, 114), s.w[0]);
    try e(@as(f64, 176), s.w[9]);
    try e(@as(f64, 500), s.visible);
    try e(s.maxScroll(), s.reveal(9, 0));
    try e(@as(f64, 0), s.reveal(0, 300));
    // The second tab starts at 118; the fade is 24.
    try e(@as(f64, 94), s.reveal(1, 300));
    try e(@as(f64, 10), s.reveal(1, 10));
}

test "pinned tabs are bare tiles that keep their place" {
    const s = Strip.init(&.{ .{ .id = 1, .kind = .pinned, .open = true }, .{ .id = 2, .kind = .pinned }, .{ .id = 3, .kind = .tab } }, 400);
    try e(@as(f64, 36), s.w[0]);
    try e(@as(f64, 40), s.x[1]);
    try e(@as(f64, 80), s.pins);
    try e(@as(f64, 210), s.visible);
}

test "a renamed tab and a chip have their own width" {
    const s = Strip.init(&.{ .{ .id = 1, .kind = .chip, .fixed = 60 }, .{ .id = 2, .kind = .tab, .fixed = 300 } }, 900);
    try e(@as(f64, 60), s.w[0]);
    try e(@as(f64, 300), s.w[1]);
}

test "a dragged tab takes the slot of the tabs whose middle it passed" {
    const cells = [_]Cell{ .{ .id = 1, .kind = .pinned }, .{ .id = 2, .kind = .tab }, .{ .id = 3, .kind = .tab }, .{ .id = 4, .kind = .tab } };
    const s = Strip.init(&cells, 2000);
    try e(@as(usize, 1), s.slotFor(1, false, s.mid(1)));
    try e(@as(usize, 1), s.slotFor(1, false, s.mid(2) - 1));
    try e(@as(usize, 2), s.slotFor(1, false, s.mid(2) + 1));
    try e(@as(usize, 3), s.slotFor(1, false, 5000));
    // Not before the pinned tab, and the pinned tab not after the others.
    try e(@as(usize, 1), s.slotFor(3, false, 0));
    try e(@as(usize, 0), s.slotFor(0, true, 5000));
}

test "zoom scales every width" {
    look.scale = 1.4;
    defer look.scale = 1;
    const s = Strip.init(&.{.{ .id = 1, .kind = .tab, .open = true }}, 5000);
    try e(@as(f64, 294), s.w[0]);
}
