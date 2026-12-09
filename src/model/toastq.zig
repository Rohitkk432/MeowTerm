//! The queue behind the in-app cards (round 2, 3g-A): at most 8 waiting, a card for "needs you" stays 8 seconds and one
//! for "finished" 5 (the values of Herdr's notification policy). Three show at once, newest first. Pure Zig; ui/toast.zig
//! draws the cards and arms one one-shot dispatch per card, so there is no timer.
const std = @import("std");

pub const capacity = 8;
pub const visible = 3;

pub const Kind = enum {
    needs_you,
    finished,

    pub fn holdMs(self: Kind) i64 {
        return switch (self) {
            .needs_you => 8000,
            .finished => 5000,
        };
    }
};

pub const Item = struct {
    id: u64,
    win: u64,
    tab: u64,
    kind: Kind,
    title: [64]u8 = undefined,
    title_len: u8 = 0,
    until_ms: i64,

    pub fn titleText(self: *const Item) []const u8 {
        return self.title[0..self.title_len];
    }
};

pub const Queue = struct {
    items: [capacity]Item = undefined,
    len: usize = 0,
    next_id: u64 = 1,

    /// Adds a card, newest first. A second card for the same tab replaces the first. The oldest goes when 8 wait.
    /// Returns the card's id.
    pub fn push(self: *Queue, win: u64, tab: u64, kind: Kind, title: []const u8, now_ms: i64) u64 {
        self.dropTab(win, tab);
        if (self.len == capacity) self.len -= 1;
        var i = self.len;
        while (i > 0) : (i -= 1) self.items[i] = self.items[i - 1];
        var it = Item{ .id = self.next_id, .win = win, .tab = tab, .kind = kind, .until_ms = now_ms + kind.holdMs() };
        var n = @min(title.len, it.title.len);
        while (n > 0 and n < title.len and title[n] & 0xC0 == 0x80) n -= 1;
        @memcpy(it.title[0..n], title[0..n]);
        it.title_len = @intCast(n);
        self.items[0] = it;
        self.len += 1;
        self.next_id += 1;
        return it.id;
    }

    pub fn dropTab(self: *Queue, win: u64, tab: u64) void {
        var i: usize = 0;
        while (i < self.len) {
            if (self.items[i].win == win and self.items[i].tab == tab) self.removeAt(i) else i += 1;
        }
    }

    fn removeAt(self: *Queue, i: usize) void {
        var j = i;
        while (j + 1 < self.len) : (j += 1) self.items[j] = self.items[j + 1];
        self.len -= 1;
    }

    /// Removes a card by id. False when it was already gone.
    pub fn remove(self: *Queue, id: u64) bool {
        for (0..self.len) |i| if (self.items[i].id == id) {
            self.removeAt(i);
            return true;
        };
        return false;
    }

    /// The cards of window `win` that show now, newest first, into `out`.
    pub fn shown(self: *const Queue, win: u64, out: []Item) []Item {
        var n: usize = 0;
        for (self.items[0..self.len]) |it| {
            if (it.win != win or n == out.len or n == visible) continue;
            out[n] = it;
            n += 1;
        }
        return out[0..n];
    }

    /// How many cards of `win` wait behind the visible ones.
    pub fn hidden(self: *const Queue, win: u64) usize {
        var n: usize = 0;
        for (self.items[0..self.len]) |it| if (it.win == win) {
            n += 1;
        };
        return n -| visible;
    }

    pub fn count(self: *const Queue, win: u64) usize {
        var n: usize = 0;
        for (self.items[0..self.len]) |it| if (it.win == win) {
            n += 1;
        };
        return n;
    }
};

test "needs you stays 8 seconds, finished 5, newest first" {
    var q = Queue{};
    const a = q.push(1, 10, .finished, "api", 1000);
    const b = q.push(1, 11, .needs_you, "web", 2000);
    try std.testing.expectEqual(@as(i64, 6000), q.items[1].until_ms);
    try std.testing.expectEqual(@as(i64, 10000), q.items[0].until_ms);
    var out: [3]Item = undefined;
    const s = q.shown(1, &out);
    try std.testing.expectEqual(@as(usize, 2), s.len);
    try std.testing.expectEqual(b, s[0].id);
    try std.testing.expect(q.remove(a));
    try std.testing.expect(!q.remove(a));
}

test "a second card for a tab replaces the first, 8 at most wait, 3 show" {
    var q = Queue{};
    _ = q.push(1, 10, .finished, "api", 0);
    _ = q.push(1, 10, .needs_you, "api", 0);
    try std.testing.expectEqual(@as(usize, 1), q.count(1));
    for (0..12) |i| _ = q.push(1, 100 + i, .finished, "t", 0);
    try std.testing.expectEqual(@as(usize, 8), q.len);
    var out: [8]Item = undefined;
    try std.testing.expectEqual(@as(usize, 3), q.shown(1, &out).len);
    try std.testing.expectEqual(@as(usize, 5), q.hidden(1));
    try std.testing.expectEqual(@as(usize, 0), q.shown(2, &out).len);
}

test "a long title is cut on a character boundary" {
    var q = Queue{};
    var long: [65]u8 = @splat('a');
    long[63] = 0xc3;
    long[64] = 0xa9;
    _ = q.push(1, 1, .finished, &long, 0);
    try std.testing.expectEqual(@as(u8, 63), q.items[0].title_len);
}
