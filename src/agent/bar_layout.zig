//! Layout of the agent bar under a terminal. The bar is a strip of fixed height with
//! chips on the left, the session id in the middle and meters and buttons on the right. When the
//! window narrows, parts leave in the reference design's order (ChatStatusBar.swift:18-24): the effort chip, then the
//! chip labels, then the usage meters, then the usage gauge. Pure: the UI measures text and passes sizes.
const std = @import("std");

const look = @import("../ui/look.zig");

pub const height: f64 = look.agent_bar.height;
pub const chip_h: f64 = look.agent_bar.control_h;
pub const gap: f64 = look.agent_bar.gap;
pub const pad: f64 = look.agent_bar.pad;
/// The session id keeps at least this much room, else it is hidden.
pub const session_min: f64 = 90;

pub const Part = enum { account, mode, model, usage, effort, session, context, remote, stop, reload, awake, gauge, meters, queue, more };
const n_parts = @typeInfo(Part).@"enum".field_names.len;

pub const Size = struct {
    /// Width with its label.
    full: f64 = 0,
    /// Width of the icon alone (labels dropped).
    short: f64 = 0,
};

pub const Input = struct {
    present: [n_parts]bool = @splat(false),
    sizes: [n_parts]Size = @splat(.{}),

    pub fn set(self: *Input, p: Part, full: f64, short: f64) void {
        self.present[@intFromEnum(p)] = true;
        self.sizes[@intFromEnum(p)] = .{ .full = full, .short = short };
    }
};

pub const Placed = struct { part: Part, x: f64, w: f64 };

pub const Plan = struct {
    /// 0 all parts; 1 no effort; 2 also labels dropped; 3 also no meters; 4 also no gauge.
    level: u8 = 0,
    items: [n_parts]Placed = undefined,
    n: usize = 0,

    pub fn find(self: *const Plan, p: Part) ?Placed {
        for (self.items[0..self.n]) |it| if (it.part == p) return it;
        return null;
    }

    pub fn partAt(self: *const Plan, x: f64) ?Part {
        for (self.items[0..self.n]) |it| if (x >= it.x and x < it.x + it.w) return it.part;
        return null;
    }
};

const left_parts = [_]Part{ .account, .mode, .model, .usage, .effort };
const right_parts = [_]Part{ .queue, .context, .remote, .stop, .reload, .awake, .gauge, .meters, .more };

fn visible(p: Part, level: u8) bool {
    return switch (p) {
        .effort => level < 1,
        .meters, .usage => level < 3,
        .gauge => level < 4,
        .account => level < 3,
        else => true,
    };
}

fn widthOf(i: Input, p: Part, level: u8) f64 {
    const s = i.sizes[@intFromEnum(p)];
    // Only the chips carry labels; the other parts keep one size.
    const chip = p == .mode or p == .model or p == .effort;
    return if (chip and level >= 2) s.short else s.full;
}

fn groupWidth(i: Input, parts: []const Part, level: u8) f64 {
    var w: f64 = 0;
    var n: usize = 0;
    for (parts) |p| {
        if (!i.present[@intFromEnum(p)] or !visible(p, level)) continue;
        w += widthOf(i, p, level);
        n += 1;
    }
    return w + gap * @as(f64, @floatFromInt(n -| 1));
}

pub fn plan(avail: f64, i: Input) Plan {
    var out = Plan{};
    var level: u8 = 0;
    while (level < 4) : (level += 1) {
        const need = groupWidth(i, &left_parts, level) + groupWidth(i, &right_parts, level) + 2 * pad + gap;
        if (need <= avail) break;
    }
    out.level = level;
    var x: f64 = pad;
    for (left_parts) |p| {
        if (!i.present[@intFromEnum(p)] or !visible(p, level)) continue;
        const w = widthOf(i, p, level);
        out.items[out.n] = .{ .part = p, .x = x, .w = w };
        out.n += 1;
        x += w + gap;
    }
    const left_end = x;
    const rw = groupWidth(i, &right_parts, level);
    var rx = @max(left_end, avail - pad - rw);
    const right_start = rx;
    for (right_parts) |p| {
        if (!i.present[@intFromEnum(p)] or !visible(p, level)) continue;
        const w = widthOf(i, p, level);
        out.items[out.n] = .{ .part = p, .x = rx, .w = w };
        out.n += 1;
        rx += w + gap;
    }
    if (i.present[@intFromEnum(Part.session)]) {
        const room = right_start - left_end - gap;
        if (room >= session_min) {
            out.items[out.n] = .{ .part = .session, .x = left_end, .w = @min(room, i.sizes[@intFromEnum(Part.session)].full) };
            out.n += 1;
        }
    }
    return out;
}

const t = std.testing;

fn sample() Input {
    var i = Input{};
    i.set(.mode, 110, 26);
    i.set(.model, 120, 26);
    i.set(.effort, 90, 26);
    i.set(.session, 260, 260);
    i.set(.context, 90, 90);
    i.set(.remote, 24, 24);
    i.set(.stop, 24, 24);
    i.set(.reload, 24, 24);
    i.set(.awake, 24, 24);
    i.set(.gauge, 24, 24);
    i.set(.meters, 120, 120);
    return i;
}

test "a wide bar shows every part, left group left and right group right" {
    const p = plan(1400, sample());
    try t.expectEqual(@as(u8, 0), p.level);
    try t.expect(p.find(.effort) != null);
    try t.expect(p.find(.session) != null);
    try t.expectEqual(pad, p.find(.mode).?.x);
    const last = p.find(.meters).?;
    try t.expectEqual(1400 - pad, last.x + last.w);
    // Nothing overlaps.
    for (p.items[0..p.n], 0..) |a, ai| for (p.items[0..p.n], 0..) |b, bi| {
        if (ai >= bi) continue;
        try t.expect(a.x + a.w <= b.x + 0.001 or b.x + b.w <= a.x + 0.001);
    };
}

test "parts leave in the reference design's order as the window narrows" {
    const i = sample();
    // Everything: 3 chips 320 + gaps, right group, padding.
    const full = plan(1000, i);
    try t.expectEqual(@as(u8, 0), full.level);
    const no_effort = plan(700, i);
    try t.expectEqual(@as(u8, 1), no_effort.level);
    try t.expect(no_effort.find(.effort) == null);
    try t.expect(no_effort.find(.meters) != null);
    const short = plan(500, i);
    try t.expectEqual(@as(u8, 2), short.level);
    try t.expectEqual(@as(f64, 26), short.find(.mode).?.w);
    const no_meters = plan(400, i);
    try t.expectEqual(@as(u8, 3), no_meters.level);
    try t.expect(no_meters.find(.meters) == null and no_meters.find(.gauge) != null);
    const tiny = plan(300, i);
    try t.expectEqual(@as(u8, 4), tiny.level);
    try t.expect(tiny.find(.gauge) == null);
}

test "the inline usage part sits after the model chip and goes before the labels do not matter" {
    var i = sample();
    i.set(.usage, 80, 80);
    const wide = plan(1400, i);
    const m = wide.find(.model).?;
    const us = wide.find(.usage).?;
    try t.expectEqual(m.x + m.w + gap, us.x);
    try t.expect(wide.find(.effort).?.x >= us.x + us.w);
    // It is dropped with the meters, at level 3.
    try t.expect(plan(400, i).find(.usage) == null);
}

test "the session id hides when it has no room, and hit testing finds parts" {
    const i = sample();
    const p = plan(400, i);
    try t.expect(p.find(.session) == null);
    const wide = plan(1400, i);
    const m = wide.find(.model).?;
    try t.expectEqual(@as(?Part, .model), wide.partAt(m.x + 5));
    try t.expectEqual(@as(?Part, null), wide.partAt(0));
    try t.expectEqual(@as(?Part, null), wide.partAt(m.x + m.w + 1));
}

test "G1: the more button is the last part on the right" {
    var i = Input{};
    i.set(.model, 100, 26);
    i.set(.context, 90, 90);
    i.set(.more, 24, 24);
    const p = plan(600, i);
    const m = p.find(.more).?;
    try t.expectEqual(600 - pad, m.x + m.w);
    try t.expect(p.find(.context).?.x + p.find(.context).?.w <= m.x);
}

test "absent parts take no room" {
    var i = Input{};
    i.set(.mode, 100, 24);
    i.set(.gauge, 24, 24);
    const p = plan(400, i);
    try t.expectEqual(@as(usize, 2), p.n);
    try t.expectEqual(@as(u8, 0), p.level);
}

test "one control height in both bar states, centred on a whole point" {
    try std.testing.expectEqual(look.agent_bar.control_h, chip_h);
    try std.testing.expect(height - chip_h >= 8);
    try std.testing.expectEqual(@floor(height / 2), @as(f64, 16));
}

test "the agent bar has no snippets part" {
    inline for (@typeInfo(Part).@"enum".field_names) |n| try t.expect(!std.mem.eql(u8, n, "snippets"));
}
