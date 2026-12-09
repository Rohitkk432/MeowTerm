//! Muted tabs (round 2, 3h-A). A muted tab keeps its state on the row and in the bell list, but posts no banner, sound,
//! Dock bounce, in-app card or webhook. Kept in memory: a tab id is only good for one run of the app.
const std = @import("std");

pub const Set = struct {
    wins: [64]u64 = @splat(0),
    tabs: [64]u64 = @splat(0),
    len: usize = 0,

    pub fn has(self: *const Set, win: u64, tab: u64) bool {
        for (0..self.len) |i| if (self.wins[i] == win and self.tabs[i] == tab) return true;
        return false;
    }

    /// Mutes or unmutes; returns the new state. A full set refuses a new mute (64 tabs is far beyond a real use).
    pub fn toggle(self: *Set, win: u64, tab: u64) bool {
        for (0..self.len) |i| if (self.wins[i] == win and self.tabs[i] == tab) {
            self.len -= 1;
            self.wins[i] = self.wins[self.len];
            self.tabs[i] = self.tabs[self.len];
            return false;
        };
        if (self.len == self.wins.len) return false;
        self.wins[self.len] = win;
        self.tabs[self.len] = tab;
        self.len += 1;
        return true;
    }

    /// A tab closed.
    pub fn forget(self: *Set, win: u64, tab: u64) void {
        if (self.has(win, tab)) _ = self.toggle(win, tab);
    }
};

test "toggle mutes and unmutes one tab of one window" {
    var s = Set{};
    try std.testing.expect(!s.has(1, 5));
    try std.testing.expect(s.toggle(1, 5));
    try std.testing.expect(s.has(1, 5));
    try std.testing.expect(!s.has(2, 5));
    try std.testing.expect(s.toggle(1, 6));
    try std.testing.expect(!s.toggle(1, 5));
    try std.testing.expect(!s.has(1, 5));
    try std.testing.expect(s.has(1, 6));
    s.forget(1, 6);
    try std.testing.expectEqual(@as(usize, 0), s.len);
}
