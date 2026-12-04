//! Sidebar row motion: when the list changes, a row that was
//! already there glides from where it was to where it is, and a new row fades in, both over 0.15 s
//! with an ease-out curve. Pure: the sidebar gives it the rows' keys and tops, and asks for the
//! offset and opacity of a row at a time. Off under Reduce Motion.
const std = @import("std");
const look = @import("look.zig");

pub const duration_ms: i64 = 150;

/// the reference design `ActivityUnderline.period`: the underline band of a working agent row crosses in 1.6 seconds.
pub const band_period_ms: i64 = 1600;

/// Where the band is, 0 to 1, at `now_ms`.
pub fn bandPhase(now_ms: i64) f64 {
    return @as(f64, @floatFromInt(@mod(now_ms, band_period_ms))) / @as(f64, @floatFromInt(band_period_ms));
}

/// A point that fades between full and `low` opacity and back, `period_ms` each way, linear.
pub fn pulseAlpha(now_ms: i64, period_ms: i64, low: f64) f64 {
    const t = @as(f64, @floatFromInt(@mod(now_ms, 2 * period_ms))) / @as(f64, @floatFromInt(period_ms));
    return 1 - (1 - low) * (if (t > 1) 2 - t else t);
}

/// The working cue's dot `k` (0 to 2): a 1.2 s loop that rises to full and falls to the floor, each dot 150 ms behind the last.
pub fn pawAlpha(now_ms: i64, k: usize) f64 {
    const half: i64 = @intCast(look.sidebar.paw_loop_ms / 2);
    const lag: i64 = @as(i64, @intCast(k)) * @as(i64, @intCast(look.sidebar.paw_stagger_ms));
    return pulseAlpha(now_ms - lag, half, look.sidebar.paw_min_alpha);
}

/// The system spinner (`ProgressView().controlSize(.small)`): twelve spokes, the bright one steps round once a second.
pub const spokes: usize = 12;

pub fn spinnerStep(now_ms: i64) usize {
    return @intCast(@mod(@divFloor(now_ms, 83), @as(i64, spokes)));
}

/// Opacity of spoke `k` (0 at twelve o'clock, clockwise) when spoke `step` leads: the ones behind it fade out.
pub fn spokeAlpha(k: usize, step: usize) f64 {
    const behind = (step + spokes - k) % spokes;
    return 1.0 - 0.85 * @as(f64, @floatFromInt(behind)) / @as(f64, spokes - 1);
}

test "the spinner's leading spoke is full and the one ahead of it is faint" {
    try std.testing.expectEqual(@as(f64, 1), spokeAlpha(3, 3));
    try std.testing.expect(spokeAlpha(4, 3) < 0.2);
    try std.testing.expect(spokeAlpha(2, 3) > spokeAlpha(1, 3));
    try std.testing.expectEqual(@as(usize, 0), spinnerStep(0));
    try std.testing.expectEqual(@as(usize, 1), spinnerStep(83));
    try std.testing.expectEqual(@as(usize, 0), spinnerStep(83 * 12));
}

test "the paw dots loop every 1.2 seconds, each 150 ms behind the one before" {
    try std.testing.expectEqual(@as(f64, 1), pawAlpha(0, 0));
    try std.testing.expectEqual(@as(f64, 1), pawAlpha(1200, 0));
    try std.testing.expectApproxEqAbs(look.sidebar.paw_min_alpha, pawAlpha(600, 0), 1e-9);
    try std.testing.expectEqual(@as(f64, 1), pawAlpha(150, 1));
    try std.testing.expect(pawAlpha(0, 2) < pawAlpha(0, 1));
}

test "the underline band repeats every 1.6 seconds" {
    try std.testing.expectEqual(@as(f64, 0), bandPhase(3200));
    try std.testing.expectEqual(@as(f64, 0.5), bandPhase(800));
}
const max_rows = 512;

pub const Motion = struct { dy: f64 = 0, alpha: f64 = 1 };

const Anim = struct { key: u64, from_dy: f64, fade_in: bool, start: i64 };

pub const Tracker = struct {
    prev_keys: [max_rows]u64 = undefined,
    prev_tops: [max_rows]f64 = undefined,
    prev_n: usize = 0,
    anims: [max_rows]Anim = undefined,
    anim_n: usize = 0,

    fn ease(t: f64) f64 {
        const x = 1 - std.math.clamp(t, 0, 1);
        return 1 - x * x * x;
    }

    fn find(self: *const Tracker, key: u64) ?usize {
        for (self.prev_keys[0..self.prev_n], 0..) |k, i| if (k == key) return i;
        return null;
    }

    /// The list changed (or not): compare with the last one and start the glides and fades.
    /// `animate` false (Reduce Motion, a drag in progress) only records the new state.
    pub fn retarget(self: *Tracker, keys: []const u64, tops: []const f64, now: i64, animate: bool) void {
        const n = @min(keys.len, max_rows);
        // Animations still running keep their start; a row that moves again continues from where it is drawn.
        var fresh: [max_rows]Anim = undefined;
        var fn_: usize = 0;
        if (animate and self.prev_n > 0) {
            for (keys[0..n], tops[0..n]) |k, top| {
                const was = self.find(k);
                if (was) |i| {
                    const shown = self.prev_tops[i] + self.sample(k, now).dy;
                    const dy = shown - top;
                    if (@abs(dy) > 0.5) {
                        fresh[fn_] = .{ .key = k, .from_dy = dy, .fade_in = false, .start = now };
                        fn_ += 1;
                    }
                } else {
                    fresh[fn_] = .{ .key = k, .from_dy = 0, .fade_in = true, .start = now };
                    fn_ += 1;
                }
            }
        }
        @memcpy(self.anims[0..fn_], fresh[0..fn_]);
        self.anim_n = fn_;
        @memcpy(self.prev_keys[0..n], keys[0..n]);
        @memcpy(self.prev_tops[0..n], tops[0..n]);
        self.prev_n = n;
    }

    pub fn sample(self: *const Tracker, key: u64, now: i64) Motion {
        for (self.anims[0..self.anim_n]) |a| if (a.key == key) {
            const t = @as(f64, @floatFromInt(now - a.start)) / @as(f64, @floatFromInt(duration_ms));
            if (t >= 1) return .{};
            const e = ease(t);
            return if (a.fade_in) .{ .alpha = e } else .{ .dy = a.from_dy * (1 - e) };
        };
        return .{};
    }

    /// A row let go away from its place: it glides from `from_dy` points off to where it is.
    pub fn seed(self: *Tracker, key: u64, from_dy: f64, now: i64) void {
        if (@abs(from_dy) <= 0.5 or self.anim_n >= max_rows) return;
        self.anims[self.anim_n] = .{ .key = key, .from_dy = from_dy, .fade_in = false, .start = now };
        self.anim_n += 1;
    }

    /// True while any row is still moving: the view keeps redrawing.
    pub fn active(self: *const Tracker, now: i64) bool {
        for (self.anims[0..self.anim_n]) |a| if (now - a.start < duration_ms) return true;
        return false;
    }
};

test "a row that moves glides back to its place, a new row fades in, then it stops" {
    var t = Tracker{};
    t.retarget(&.{ 1, 2 }, &.{ 0, 34 }, 0, true); // first list: nothing animates
    try std.testing.expect(!t.active(0));
    // Row 3 is inserted between 1 and 2: row 2 moves down 34, row 3 is new.
    t.retarget(&.{ 1, 3, 2 }, &.{ 0, 34, 68 }, 1000, true);
    try std.testing.expect(t.active(1010));
    const m2 = t.sample(2, 1000);
    try std.testing.expectApproxEqAbs(@as(f64, -34), m2.dy, 0.01); // starts where it was
    try std.testing.expectEqual(@as(f64, 1), m2.alpha);
    const m3 = t.sample(3, 1000);
    try std.testing.expectEqual(@as(f64, 0), m3.alpha);
    const mid = t.sample(2, 1075);
    try std.testing.expect(mid.dy < 0 and mid.dy > -34);
    try std.testing.expectEqual(@as(f64, 0), t.sample(2, 1150).dy);
    try std.testing.expectEqual(@as(f64, 1), t.sample(3, 1150).alpha);
    try std.testing.expect(!t.active(1150));
    // Row 1 did not move.
    try std.testing.expectEqual(@as(f64, 0), t.sample(1, 1000).dy);
}

test "no animation when it is switched off, and an unchanged list is quiet" {
    var t = Tracker{};
    t.retarget(&.{ 1, 2 }, &.{ 0, 34 }, 0, true);
    t.retarget(&.{ 2, 1 }, &.{ 0, 34 }, 5, false);
    try std.testing.expect(!t.active(6));
    t.retarget(&.{ 2, 1 }, &.{ 0, 34 }, 10, true);
    try std.testing.expect(!t.active(11));
}

test "a row let go away from its place glides back" {
    var t = Tracker{};
    t.seed(7, 40, 1000);
    try std.testing.expect(t.active(1010));
    try std.testing.expectEqual(@as(f64, 40), t.sample(7, 1000).dy);
    try std.testing.expectEqual(@as(f64, 0), t.sample(7, 1000 + duration_ms).dy);
    t.seed(8, 0.2, 1000);
    try std.testing.expectEqual(@as(usize, 1), t.anim_n);
}

test "a pulse goes down to low in one period and back in the next" {
    try std.testing.expectEqual(@as(f64, 1), pulseAlpha(0, 500, 0.35));
    try std.testing.expectApproxEqAbs(@as(f64, 0.35), pulseAlpha(500, 500, 0.35), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 1), pulseAlpha(1000, 500, 0.35), 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 0.675), pulseAlpha(250, 500, 0.35), 0.0001);
}
