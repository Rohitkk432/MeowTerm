//! The horizontal tab strip's arithmetic (R7), a port of the reference design's `TabStrip` (WorkspaceView.swift:684-880):
//! tabs share the strip at 220 down to 90 wide each, then show the first letters of their names with the
//! active tab's name before them, down to 72; past that the strip scrolls with `»N` after it. A tab group
//! has a chip before its tabs. Everything is a function of the width alone, so a switch, a new tab or a
//! scroll measures nothing. Pure Zig.
//! shortcut: at most `max_tabs` (4096) tabs and `max_chips` (512) group chips are laid out; far above real use. Size the arrays from the count if it is ever reached.
const std = @import("std");
const look = @import("look.zig");

pub const max_tabs = 4096;
pub const max_chips = 512;

const S = look.strip;

/// What a tab shows beside its mark.
pub const Label = enum { name, letters, mark };

fn sc(v: f64) f64 {
    return look.z(v);
}

/// Where a tab's mark is centred, from the tab's left edge: `name` and `letters` after their
/// leading padding; `mark` fills the room after `Space.sm`, so it is centred in what is left.
pub fn markCx(label: Label, tab_w: f64) f64 {
    const half = sc(look.sidebar.mark_box) / 2;
    return switch (label) {
        .name => sc(S.lead_name) + half,
        .letters => sc(S.lead_letters) + half,
        .mark => (sc(S.lead_mark) + tab_w) / 2,
    };
}

/// Where a tab's name starts, from the tab's left edge: leading padding, the mark, the gap.
pub fn textX(label: Label) f64 {
    const mark = sc(look.sidebar.mark_box);
    return switch (label) {
        .name => sc(S.lead_name) + mark + sc(S.gap_name),
        .letters => sc(S.lead_letters) + mark + sc(S.gap_letters),
        .mark => 0,
    };
}

/// The × is centred this far from the tab's right edge: its 18 pt box ends at the edge (`TabItem.item`: select, then close).
pub fn closeFromRight() f64 {
    return sc(S.close_box) / 2;
}

/// A group's chip: before tab `before` (`count` means after the last), its width with its name, and
/// whether the group is folded (a folded chip keeps its name).
pub const Chip = struct { id: u64, before: usize, named: f64, folded: bool };

pub const Shown = struct {
    first: i64 = 0,
    last: i64 = std.math.maxInt(i32),
    leading: bool = false,
    trailing: bool = false,

    pub fn hides(self: Shown, index: usize) bool {
        const i: i64 = @intCast(index);
        return i < self.first or i > self.last;
    }
};

pub const Strip = struct {
    count: usize,
    tab: f64,
    label: Label,
    /// The active tab's name before the strip, this wide; 0 while the tabs show theirs.
    name: f64,
    /// More tabs than fit at their narrowest: the strip scrolls, `»N` after it.
    overflows: bool,
    /// The scrolling part's width.
    visible: f64,
    nchips: usize,
    chips: [max_chips]Chip = undefined,
    chip_w: [max_chips]f64 = undefined,
    tab_x: [max_tabs]f64 = undefined,
    chip_x: [max_chips]f64 = undefined,

    pub fn init(count_in: usize, width: f64, chips_in: []const Chip) Strip {
        const gap = S.gap;
        const count = @min(count_in, max_tabs);
        const nchips = @min(chips_in.len, max_chips);
        const n: f64 = @floatFromInt(@max(count, 1));
        const gaps = gap * (n - 1);
        var self: Strip = undefined;
        self.count = count;
        self.nchips = nchips;
        @memcpy(self.chips[0..nchips], chips_in[0..nchips]);

        const named_room = chipRoom(self.chips[0..nchips], true);
        const required_named = n * S.tab_named + gaps;
        const named = width >= required_named + named_room;
        var room = width - chipRoom(self.chips[0..nchips], named);
        const title = @min(S.name_max, width / 4);
        self.name = if (!named and title >= S.tab_min) title else 0;
        if (self.name > 0) room -= self.name + gap;
        self.overflows = room < n * S.tab_letters + gaps;
        if (self.overflows) room -= S.overflow + gap;
        for (self.chips[0..nchips], 0..) |c, k| self.chip_w[k] = if (named or c.folded) c.named else S.dot_chip;
        if (!self.overflows) {
            self.label = if (named) .name else .letters;
            self.tab = @min(S.tab_max, @max(S.tab_min, (room - gaps) / n));
        } else if (room >= S.tab_letters) {
            // Whole tabs across the room, scrolled to the start.
            const fit = @max(1.0, @floor((room + gap) / (S.tab_letters + gap)));
            self.label = .letters;
            self.tab = @min(S.tab_named, (room + gap) / fit - gap);
        } else {
            self.label = .mark;
            self.tab = S.tab_min;
        }
        self.visible = @max(0, room + chipRoom(self.chips[0..nchips], named));
        // Walked once: the chips before each tab, then the tab.
        var x: f64 = 0;
        var next: usize = 0;
        var index: usize = 0;
        while (index <= count) : (index += 1) {
            while (next < nchips and self.chips[next].before <= index) {
                self.chip_x[next] = x;
                x += self.chip_w[next] + gap;
                next += 1;
            }
            if (index < count) {
                self.tab_x[index] = x;
                x += self.tab + gap;
            }
        }
        return self;
    }

    fn chipRoom(chips: []const Chip, named: bool) f64 {
        var total: f64 = 0;
        for (chips) |c| total += (if (named or c.folded) c.named else S.dot_chip) + S.gap;
        return total;
    }

    pub fn slot(self: *const Strip) f64 {
        return self.tab + S.gap;
    }

    pub fn minX(self: *const Strip, index: usize) f64 {
        if (index < self.count) return self.tab_x[index];
        return if (index == 0) 0 else self.content() + S.gap;
    }

    pub fn maxX(self: *const Strip, index: usize) f64 {
        return self.minX(index) + self.tab;
    }

    pub fn chipMinX(self: *const Strip, k: usize) f64 {
        return if (k < self.nchips) self.chip_x[k] else 0;
    }

    pub fn chipMaxX(self: *const Strip, k: usize) f64 {
        return self.chipMinX(k) + (if (k < self.nchips) self.chip_w[k] else 0);
    }

    /// The width of everything in the strip.
    pub fn content(self: *const Strip) f64 {
        const tabs: f64 = if (self.count > 0) self.tab_x[self.count - 1] + self.tab else 0;
        const chips: f64 = if (self.nchips > 0) self.chipMaxX(self.nchips - 1) else 0;
        return @max(tabs, chips);
    }

    /// The most the strip takes: every tab at full size, and the chips with their names.
    pub fn cap(self: *const Strip) f64 {
        var total: f64 = @as(f64, @floatFromInt(self.count)) * (S.tab_max + S.gap);
        for (self.chips[0..self.nchips]) |c| total += c.named + S.gap;
        return total;
    }

    /// The tabs wholly in view with the strip scrolled to `offset`, and whether there is more past either edge.
    pub fn shown(self: *const Strip, offset: f64) Shown {
        const lo = offset - 0.5;
        const hi = offset + self.visible + 0.5;
        const cnt: i64 = @intCast(self.count);
        var first: i64 = @min(cnt, @max(0, @as(i64, @intFromFloat(@ceil(lo / self.slot())))));
        while (first > 0 and self.minX(@intCast(first - 1)) >= lo) first -= 1;
        while (first < cnt and self.minX(@intCast(first)) < lo) first += 1;
        var last: i64 = @min(cnt - 1, @max(-1, @as(i64, @intFromFloat(@floor((hi + S.gap) / self.slot()))) - 1));
        while (last + 1 < cnt and self.maxX(@intCast(last + 1)) <= hi) last += 1;
        while (last >= 0 and self.maxX(@intCast(last)) > hi) last -= 1;
        return .{ .first = first, .last = last, .leading = offset > 0.5, .trailing = offset + self.visible < self.content() - 0.5 };
    }

    /// How many tabs are not wholly in view.
    pub fn hidden(self: *const Strip, s: Shown) usize {
        const cnt: i64 = @intCast(self.count);
        const inview = @max(0, @min(s.last, cnt - 1) - s.first + 1);
        return @intCast(cnt - inview);
    }

    /// Where to scroll from `offset` so tab `index` is wholly in view, clear of the soft edge on a side with
    /// more past it. Null when it is in view already.
    pub fn reveal(self: *const Strip, index: usize, offset: f64) ?f64 {
        if (index >= self.count or self.visible <= 0) return null;
        const lo = self.minX(index) - (if (index > 0) S.fade else 0);
        const hi = self.maxX(index) + (if (index + 1 < self.count) S.fade else 0);
        var target = offset;
        if (hi > target + self.visible) target = hi - self.visible;
        if (lo < target) target = lo;
        target = @min(@max(target, 0), @max(0, self.content() - self.visible));
        return if (@abs(target - offset) >= 0.5) target else null;
    }

    /// The tab under `x`, measured from the strip's left edge plus the scroll offset. The gap belongs to none.
    pub fn tabAt(self: *const Strip, x: f64) ?usize {
        for (0..self.count) |i| if (x >= self.minX(i) and x < self.maxX(i)) return i;
        return null;
    }

    pub fn chipAt(self: *const Strip, x: f64) ?usize {
        for (0..self.nchips) |k| if (x >= self.chipMinX(k) and x < self.chipMaxX(k)) return k;
        return null;
    }

    /// A dragged tab kept inside the strip: `dx` from where it started.
    pub fn clampDrag(self: *const Strip, from: usize, dx: f64) f64 {
        return @min(@max(dx, -self.minX(from)), @max(0, self.content() - self.maxX(from)));
    }

    /// Where tab `from` dragged by `dx` would land: past a tab once its middle is past that tab's middle third
    ///.
    pub fn dragTarget(self: *const Strip, from: usize, dx: f64) usize {
        const c = self.minX(from) + self.tab / 2 + dx;
        var to = from;
        if (dx > 0) {
            var k = from + 1;
            while (k < self.count) : (k += 1) {
                if (!(c > (self.minX(k) + self.maxX(k)) / 2 + self.tab / 6)) break;
                to = k;
            }
        } else if (dx < 0) {
            var k = from;
            while (k > 0) {
                k -= 1;
                if (!(c < (self.minX(k) + self.maxX(k)) / 2 - self.tab / 6)) break;
                to = k;
            }
        }
        return to;
    }

    /// How far tab `index` is moved while tab `from` is dragged toward `to`: the dragged one with the pointer, the
    /// ones it passes one slot aside.
    pub fn tabShift(self: *const Strip, from: usize, to: usize, dx: f64, index: usize) f64 {
        if (index == from) return dx;
        const step = self.slot();
        if (from < to and index > from and index <= to) return -step;
        if (from > to and index < from and index >= to) return step;
        return 0;
    }

    /// The same for chip `k`, which sits before tab `chips[k].before`.
    pub fn chipShift(self: *const Strip, from: usize, to: usize, k: usize) f64 {
        if (k >= self.nchips) return 0;
        const before = self.chips[k].before;
        const step = self.slot();
        if (from < to and before > from and before <= to) return -step;
        if (from > to and before > to and before <= from) return step;
        return 0;
    }

    /// The gap a dragged tab would land in when its centre is at `x`: 0 to `count`.
    pub fn insertIndex(self: *const Strip, x: f64) usize {
        var n: usize = 0;
        for (0..self.count) |i| {
            if (x > (self.minX(i) + self.maxX(i)) / 2) n += 1;
        }
        return n;
    }
};

/// The first letters a tab shows when it is too narrow for its name: as many as fit `room` points at
/// `char_w` each, at least one. Never splits a UTF-8 sequence.
pub fn letters(name: []const u8, room: f64, char_w: f64) []const u8 {
    const want: usize = @max(1, @as(usize, @intFromFloat(@max(room, 0) / @max(char_w, 1))));
    var i: usize = 0;
    var n: usize = 0;
    while (i < name.len and n < want) {
        const b = name[i];
        i += if (b < 0x80) 1 else if (b < 0xE0) 2 else if (b < 0xF0) 3 else 4;
        n += 1;
    }
    return name[0..@min(i, name.len)];
}

// Tests

const T = std.testing;

test "a few tabs share the width at full size" {
    const s = Strip.init(3, 800, &.{});
    try T.expect(!s.overflows);
    try T.expectEqual(Label.name, s.label);
    try T.expectEqual(@as(f64, 220), s.tab);
    try T.expectEqual(@as(f64, 0), s.name);
    try T.expectEqual(@as(f64, 0), s.minX(0));
    try T.expectEqual(@as(f64, 224), s.minX(1));
}

test "tabs narrow to 90 and keep names, then drop to letters with the active name before them" {
    // 6 tabs: 90 each need 6*90+20 = 560.
    const named = Strip.init(6, 560, &.{});
    try T.expectEqual(Label.name, named.label);
    try T.expectEqual(@as(f64, 90), named.tab);
    // Two tabs in 180: too narrow for names, still wide enough that nothing scrolls.
    const letters_ = Strip.init(2, 180, &.{});
    try T.expectEqual(Label.letters, letters_.label);
    try T.expect(!letters_.overflows);
    try T.expectEqual(@as(f64, 88), letters_.tab);
    // Six tabs just under 560: the active tab's name moves before the strip, and it scrolls.
    const moved = Strip.init(6, 559, &.{});
    try T.expect(moved.name > 0 and moved.overflows);
}

test "past 72 the strip scrolls with the overflow button and whole tabs fit" {
    const s = Strip.init(10, 800, &.{});
    try T.expect(s.overflows);
    try T.expectEqual(Label.letters, s.label);
    try T.expectEqual(@as(f64, 160), s.name);
    // room = 800 - 164 - 40 = 596 -> 7 whole tabs
    try T.expectApproxEqAbs(@as(f64, 596), s.visible, 0.001);
    try T.expectApproxEqAbs(@as(f64, 600.0 / 7.0 - 4.0), s.tab, 0.001);
    const sh = s.shown(0);
    try T.expectEqual(@as(i64, 0), sh.first);
    try T.expectEqual(@as(i64, 6), sh.last);
    try T.expect(!sh.leading and sh.trailing);
    try T.expectEqual(@as(usize, 3), s.hidden(sh));
}

test "a strip too narrow for one tab shows marks alone" {
    const s = Strip.init(5, 100, &.{});
    try T.expect(s.overflows);
    try T.expectEqual(Label.mark, s.label);
    try T.expectEqual(@as(f64, 48), s.tab);
}

test "reveal scrolls the active tab clear of the soft edges" {
    const s = Strip.init(10, 800, &.{});
    try T.expect(s.reveal(0, 0) == null);
    const to9 = s.reveal(9, 0).?;
    try T.expectApproxEqAbs(s.content() - s.visible, to9, 0.001);
    const back = s.reveal(2, to9).?;
    try T.expectApproxEqAbs(s.minX(2) - 20, back, 0.001);
    try T.expect(s.reveal(2, back) == null);
    const sh = s.shown(to9);
    try T.expect(sh.leading and !sh.trailing);
    try T.expect(sh.hides(0) and !sh.hides(9));
}

test "a group's chip takes room before its tabs, as a dot while tabs show letters" {
    const chips = [_]Chip{.{ .id = 7, .before = 1, .named = 80, .folded = false }};
    const wide = Strip.init(3, 800, &chips);
    try T.expectEqual(@as(f64, 80), wide.chip_w[0]);
    try T.expectEqual(@as(f64, 224), wide.chipMinX(0)); // after tab 0
    try T.expectEqual(@as(f64, 224 + 84), wide.minX(1));
    try T.expectEqual(@as(?usize, 0), wide.chipAt(230));
    const narrow = Strip.init(8, 600, &chips);
    try T.expectEqual(@as(f64, 22), narrow.chip_w[0]);
    const folded = [_]Chip{.{ .id = 7, .before = 0, .named = 80, .folded = true }};
    try T.expectEqual(@as(f64, 80), Strip.init(8, 600, &folded).chip_w[0]);
}

test "hit testing and the drag landing gap" {
    const s = Strip.init(3, 800, &.{});
    try T.expectEqual(@as(?usize, 1), s.tabAt(300));
    try T.expect(s.tabAt(222) == null); // the gap
    try T.expect(s.tabAt(5000) == null);
    try T.expectEqual(@as(usize, 0), s.insertIndex(50));
    try T.expectEqual(@as(usize, 1), s.insertIndex(150));
    try T.expectEqual(@as(usize, 3), s.insertIndex(700));
}

test "letters never split a character" {
    try T.expectEqualStrings("Bu", letters("Build", 14, 7));
    try T.expectEqualStrings("é", letters("éa", 1, 7));
    try T.expectEqualStrings("Build", letters("Build", 500, 7));
}

test "a dragged tab passes a neighbour past its middle third and the neighbour slides aside" {
    const s = Strip.init(4, 900, &.{});
    // Tab 1 dragged right by a little: still home. Past tab 2's middle third: lands at 2.
    try T.expectEqual(@as(usize, 1), s.dragTarget(1, 20));
    try T.expectEqual(@as(usize, 1), s.dragTarget(1, 250));
    try T.expectEqual(@as(usize, 2), s.dragTarget(1, 270));
    try T.expectEqual(@as(usize, 1), s.dragTarget(1, -20));
    try T.expectEqual(@as(usize, 0), s.dragTarget(1, -270));
    // Shifts: the dragged one follows, the passed one moves a slot back.
    try T.expectEqual(@as(f64, 250), s.tabShift(1, 2, 250, 1));
    try T.expectEqual(@as(f64, -224), s.tabShift(1, 2, 250, 2));
    try T.expectEqual(@as(f64, 0), s.tabShift(1, 2, 250, 3));
    try T.expectEqual(@as(f64, 224), s.tabShift(2, 0, -400, 0));
    try T.expectEqual(@as(f64, 224), s.tabShift(2, 0, -400, 1));
    // Kept inside the strip.
    try T.expectEqual(@as(f64, -224), s.clampDrag(1, -900));
    try T.expectEqual(@as(f64, 224 * 2), s.clampDrag(1, 900));
}

test "a chip before a passed tab moves with it" {
    const chips = [_]Chip{.{ .id = 7, .before = 2, .named = 80, .folded = false }};
    const s = Strip.init(4, 900, &chips);
    try T.expectEqual(@as(f64, -s.slot()), s.chipShift(1, 3, 0));
    try T.expectEqual(@as(f64, 0), s.chipShift(2, 3, 0));
    try T.expectEqual(@as(f64, s.slot()), s.chipShift(3, 0, 0));
}

test "N30: the x is 9 from the tab edge, text starts at 34 (name) and 28 (letters), the mark centres in a narrow tab" {
    try T.expectEqual(@as(f64, 9), closeFromRight());
    try T.expectEqual(@as(f64, 34), textX(.name));
    try T.expectEqual(@as(f64, 28), textX(.letters));
    try T.expectEqual(@as(f64, 19), markCx(.name, 200));
    try T.expectEqual(@as(f64, 15), markCx(.letters, 80));
    try T.expectEqual(@as(f64, (6 + 48) / 2), markCx(.mark, 48));
}
