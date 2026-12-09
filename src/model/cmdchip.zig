//! The exit chip of a row (round 2, 3s-A): when a shell command ends in a tab you are not looking at, the row shows its
//! exit code and how long it ran until you open the tab. A command that ran long enough also posts a banner.
//! Pure Zig; ui/sidebar.zig draws the chip and ui/commands.zig records the result from Ghostty's COMMAND_FINISHED.
const std = @import("std");

pub const Result = struct { win: u64, tab: u64, exit: i64, secs: u64 };

pub const Store = struct {
    items: [32]Result = undefined,
    len: usize = 0,

    /// Keeps the latest result of a tab. The oldest is dropped when the store is full.
    pub fn put(self: *Store, r: Result) void {
        self.clear(r.win, r.tab);
        if (self.len == self.items.len) {
            std.mem.copyForwards(Result, self.items[0 .. self.len - 1], self.items[1..self.len]);
            self.len -= 1;
        }
        self.items[self.len] = r;
        self.len += 1;
    }

    pub fn get(self: *const Store, win: u64, tab: u64) ?Result {
        for (self.items[0..self.len]) |r| if (r.win == win and r.tab == tab) return r;
        return null;
    }

    pub fn clear(self: *Store, win: u64, tab: u64) void {
        var i: usize = 0;
        while (i < self.len) {
            if (self.items[i].win == win and self.items[i].tab == tab) {
                self.items[i] = self.items[self.len - 1];
                self.len -= 1;
            } else i += 1;
        }
    }
};

/// "exit 1 · 2m 14s", "done · 8s". A success reads "done" so the chip is not an alarm.
pub fn text(buf: []u8, exit: i64, secs: u64) []const u8 {
    var tb: [16]u8 = undefined;
    const t = duration(&tb, secs);
    if (exit == 0) return std.fmt.bufPrint(buf, "done \u{b7} {s}", .{t}) catch "done";
    return std.fmt.bufPrint(buf, "exit {d} \u{b7} {s}", .{ exit, t }) catch "exit";
}

pub fn duration(buf: []u8, secs: u64) []const u8 {
    if (secs < 60) return std.fmt.bufPrint(buf, "{d}s", .{secs}) catch "";
    if (secs < 3600) return std.fmt.bufPrint(buf, "{d}m {d}s", .{ secs / 60, secs % 60 }) catch "";
    return std.fmt.bufPrint(buf, "{d}h {d}m", .{ secs / 3600, secs % 3600 / 60 }) catch "";
}

/// Whether a command of `secs` posts a banner: the setting is the least number of seconds; 0 is never.
pub fn wantsBanner(secs: u64, min_secs: u32) bool {
    return min_secs > 0 and secs >= min_secs;
}

test "chip text names the exit code and the time" {
    var b: [48]u8 = undefined;
    try std.testing.expectEqualStrings("exit 1 \u{b7} 2m 14s", text(&b, 1, 134));
    try std.testing.expectEqualStrings("done \u{b7} 8s", text(&b, 0, 8));
    try std.testing.expectEqualStrings("exit 130 \u{b7} 1h 5m", text(&b, 130, 3900));
}

test "the banner needs the setting and a long enough run" {
    try std.testing.expect(wantsBanner(30, 30));
    try std.testing.expect(!wantsBanner(29, 30));
    try std.testing.expect(!wantsBanner(999, 0));
}

test "the store keeps one result per tab and drops the oldest when full" {
    var s = Store{};
    s.put(.{ .win = 1, .tab = 1, .exit = 1, .secs = 5 });
    s.put(.{ .win = 1, .tab = 1, .exit = 0, .secs = 6 });
    try std.testing.expectEqual(@as(usize, 1), s.len);
    try std.testing.expectEqual(@as(i64, 0), s.get(1, 1).?.exit);
    for (2..40) |i| s.put(.{ .win = 1, .tab = i, .exit = 0, .secs = 1 });
    try std.testing.expectEqual(@as(usize, 32), s.len);
    try std.testing.expect(s.get(1, 1) == null);
    s.clear(1, 39);
    try std.testing.expect(s.get(1, 39) == null);
}
