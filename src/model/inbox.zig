//! The notifications centre's list: the last 50 events, newest first, in memory only (a saved list would hold tab ids that
//! no longer exist). Pure Zig; the app keeps one `Log` and the bell in the title row reads it.
const std = @import("std");

pub const capacity = 50;

pub const Kind = enum { needs_approval, finished, notice };

pub const Event = struct {
    kind: Kind,
    /// The window and tab the event came from; a click selects the tab if it still exists.
    win: u64 = 0,
    tab: u64 = 0,
    /// "api-refactor"; the notification's title for a terminal notice.
    title: [64]u8 = undefined,
    title_len: u8 = 0,
    /// "Claude · api", or the body of a terminal notice.
    detail: [96]u8 = undefined,
    detail_len: u8 = 0,
    /// Seconds since 1970.
    at: i64 = 0,
    seen: bool = false,

    pub fn titleText(self: *const Event) []const u8 {
        return self.title[0..self.title_len];
    }
    pub fn detailText(self: *const Event) []const u8 {
        return self.detail[0..self.detail_len];
    }
};

fn put(dst: []u8, s: []const u8) u8 {
    // Cut at a character boundary, not in the middle of a multi-byte character.
    var n = @min(s.len, dst.len);
    while (n > 0 and n < s.len and s[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(dst[0..n], s[0..n]);
    return @intCast(n);
}

pub const Log = struct {
    items: [capacity]Event = undefined,
    len: usize = 0,
    /// Index of the newest event; older ones follow going backwards.
    head: usize = 0,

    pub fn push(self: *Log, kind: Kind, win: u64, tab: u64, title: []const u8, detail: []const u8, at: i64) void {
        self.head = (self.head + 1) % capacity;
        var e = Event{ .kind = kind, .win = win, .tab = tab, .at = at };
        e.title_len = put(&e.title, title);
        e.detail_len = put(&e.detail, detail);
        self.items[self.head] = e;
        if (self.len < capacity) self.len += 1;
    }

    /// Event `i`, 0 being the newest.
    pub fn get(self: *const Log, i: usize) ?*const Event {
        if (i >= self.len) return null;
        return &self.items[(self.head + capacity - i) % capacity];
    }

    pub fn unseen(self: *const Log) usize {
        var n: usize = 0;
        for (0..self.len) |i| if (!self.get(i).?.seen) {
            n += 1;
        };
        return n;
    }

    pub fn markSeen(self: *Log) void {
        for (0..self.len) |i| self.items[(self.head + capacity - i) % capacity].seen = true;
    }

    pub fn clear(self: *Log) void {
        self.len = 0;
    }
};

/// "now", "2m", "14m", "3h", "2d": how long ago, as the History rows say it.
pub fn agoText(buf: []u8, now: i64, at: i64) []const u8 {
    const d = @max(now - at, 0);
    const r = if (d < 60) std.fmt.bufPrint(buf, "now", .{}) else if (d < 3600) std.fmt.bufPrint(buf, "{d}m ago", .{@divFloor(d, 60)}) else if (d < 86400) std.fmt.bufPrint(buf, "{d}h ago", .{@divFloor(d, 3600)}) else std.fmt.bufPrint(buf, "{d}d ago", .{@divFloor(d, 86400)});
    return r catch "";
}

/// What an event says about its title: "needs approval", "finished", or nothing for a terminal notice.
pub fn verb(k: Kind) []const u8 {
    return switch (k) {
        .needs_approval => "needs approval",
        .finished => "finished",
        .notice => "",
    };
}

test "newest first, the oldest of 51 events is dropped" {
    var log = Log{};
    for (0..capacity + 1) |i| {
        var b: [8]u8 = undefined;
        log.push(.finished, 1, i, std.fmt.bufPrint(&b, "t{d}", .{i}) catch "", "", @intCast(i));
    }
    try std.testing.expectEqual(@as(usize, capacity), log.len);
    try std.testing.expectEqualStrings("t50", log.get(0).?.titleText());
    try std.testing.expectEqualStrings("t1", log.get(capacity - 1).?.titleText());
    try std.testing.expect(log.get(capacity) == null);
}

test "unseen counts until the list is opened" {
    var log = Log{};
    log.push(.needs_approval, 1, 2, "api", "Claude \u{b7} api", 100);
    log.push(.finished, 1, 3, "docs", "", 120);
    try std.testing.expectEqual(@as(usize, 2), log.unseen());
    log.markSeen();
    try std.testing.expectEqual(@as(usize, 0), log.unseen());
    log.push(.notice, 0, 0, "Build", "done", 130);
    try std.testing.expectEqual(@as(usize, 1), log.unseen());
    log.clear();
    try std.testing.expectEqual(@as(usize, 0), log.len);
}

test "long text is cut on a character boundary" {
    var log = Log{};
    var long: [160]u8 = undefined;
    for (0..80) |i| {
        long[2 * i] = 0xC3;
        long[2 * i + 1] = 0xA9;
    }
    log.push(.notice, 0, 0, &long, &long, 0);
    const e = log.get(0).?;
    try std.testing.expect(e.title_len <= 64 and e.title_len % 2 == 0);
    try std.testing.expect(std.unicode.utf8ValidateSlice(e.titleText()));
}

test "age text" {
    var b: [16]u8 = undefined;
    try std.testing.expectEqualStrings("now", agoText(&b, 100, 90));
    try std.testing.expectEqualStrings("14m ago", agoText(&b, 1000, 1000 - 14 * 60));
    try std.testing.expectEqualStrings("3h ago", agoText(&b, 100000, 100000 - 3 * 3600));
    try std.testing.expectEqualStrings("2d ago", agoText(&b, 1000000, 1000000 - 2 * 86400));
}
