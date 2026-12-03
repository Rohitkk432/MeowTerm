//! When MeowTerm makes a sound or bounces the Dock (KORE-PARITY N1, N2). Pure so it can be tested.
const std = @import("std");

pub const Kind = enum { bell, notification, finished, approval };

pub const Bounce = enum { informational, critical };

/// Only when the user is not looking at that terminal: a tab in the background, or the app not in front.
pub fn shouldAlert(app_active: bool, background_tab: bool) bool {
    return !app_active or background_tab;
}

/// A desktop notification (an approval, in Kore's words) bounces until the app is activated; a bell
/// or a finished command bounces once.
pub fn bounce(kind: Kind) Bounce {
    return if (kind == .notification or kind == .approval) .critical else .informational;
}

/// The sound and bounce choices of the three settings groups.
pub const Choices = struct {
    finished_sound: ?[]const u8 = null,
    finished_bounce: bool = false,
    alert_sound: ?[]const u8 = null,
    alert_bounce: bool = false,
    /// `approval_*_set` false: an agent that needs you uses the notification pair, as before.
    approval_sound_set: bool = false,
    approval_sound: ?[]const u8 = null,
    approval_bounce: ?bool = null,
};

pub const Pair = struct { sound: ?[]const u8, bounce: bool };

pub fn pair(kind: Kind, c: Choices) Pair {
    return switch (kind) {
        .finished => .{ .sound = c.finished_sound, .bounce = c.finished_bounce },
        .bell, .notification => .{ .sound = c.alert_sound, .bounce = c.alert_bounce },
        .approval => .{
            .sound = if (c.approval_sound_set) c.approval_sound else c.alert_sound,
            .bounce = c.approval_bounce orelse c.alert_bounce,
        },
    };
}

/// NSRequestUserAttentionType: critical 0, informational 10.
pub fn bounceCode(b: Bounce) u64 {
    return if (b == .critical) 0 else 10;
}

test "alert only when the terminal is not in front" {
    try std.testing.expect(!shouldAlert(true, false));
    try std.testing.expect(shouldAlert(true, true));
    try std.testing.expect(shouldAlert(false, false));
    try std.testing.expect(shouldAlert(false, true));
}

test "bounce kind follows the trigger" {
    try std.testing.expectEqual(Bounce.informational, bounce(.bell));
    try std.testing.expectEqual(Bounce.informational, bounce(.finished));
    try std.testing.expectEqual(Bounce.critical, bounce(.notification));
    try std.testing.expectEqual(@as(u64, 10), bounceCode(bounce(.bell)));
    try std.testing.expectEqual(@as(u64, 0), bounceCode(bounce(.notification)));
}

test "an approval has its own pair once set, else it uses the notification pair" {
    var c = Choices{ .finished_sound = "Hero", .alert_sound = "Ping", .alert_bounce = true };
    try std.testing.expectEqualStrings("Hero", pair(.finished, c).sound.?);
    try std.testing.expectEqualStrings("Ping", pair(.bell, c).sound.?);
    try std.testing.expectEqualStrings("Ping", pair(.approval, c).sound.?);
    try std.testing.expect(pair(.approval, c).bounce);
    c.approval_sound_set = true;
    c.approval_sound = null;
    c.approval_bounce = false;
    try std.testing.expect(pair(.approval, c).sound == null);
    try std.testing.expect(!pair(.approval, c).bounce);
    try std.testing.expectEqual(Bounce.critical, bounce(.approval));
}
