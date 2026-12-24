//! The queue behind the in-app cards: at most 8 waiting. A card for "needs you" stays until the agent has its answer or the
//! card is dismissed, one for "finished" 5 seconds. Three show at once: those that need you first, then the newest. Pure;
//! ui/toast.zig draws the cards and arms one dispatch per finished card, so there is no timer.
const std = @import("std");

pub const capacity = 8;
pub const visible = 3;

pub const Kind = enum {
    needs_you,
    finished,

    /// How long the card stays, in milliseconds; null until something removes it.
    pub fn holdMs(self: Kind) ?i64 {
        return switch (self) {
            .needs_you => null,
            .finished => 5000,
        };
    }
};

pub const Item = struct {
    id: u64,
    win: u64,
    tab: u64,
    /// The pane whose agent the card speaks of.
    pane: u64,
    kind: Kind,
    title: [64]u8 = undefined,
    title_len: u8 = 0,
    /// The second line: "Claude asks: make this edit to ratelimit.go?".
    line: [120]u8 = undefined,
    line_len: u8 = 0,

    pub fn titleText(self: *const Item) []const u8 {
        return self.title[0..self.title_len];
    }

    pub fn lineText(self: *const Item) []const u8 {
        return self.line[0..self.line_len];
    }
};

/// Copies what fits of `s`, cut between two characters.
fn put(dst: []u8, s: []const u8) u8 {
    var n = @min(s.len, dst.len);
    while (n > 0 and n < s.len and s[n] & 0xC0 == 0x80) n -= 1;
    @memcpy(dst[0..n], s[0..n]);
    return @intCast(n);
}

/// The second line of a card: what the agent asks, or how long it worked. The question starts small after "asks:".
pub fn lineOf(buf: []u8, agent: []const u8, kind: Kind, question: []const u8, secs: i64) []const u8 {
    return switch (kind) {
        .needs_you => if (question.len == 0)
            std.fmt.bufPrint(buf, "{s} needs your answer", .{agent}) catch ""
        else if (question.len > 1 and std.ascii.isUpper(question[0]) and std.ascii.isLower(question[1]))
            std.fmt.bufPrint(buf, "{s} asks: {c}{s}", .{ agent, std.ascii.toLower(question[0]), question[1..] }) catch ""
        else
            std.fmt.bufPrint(buf, "{s} asks: {s}", .{ agent, question }) catch "",
        .finished => if (secs < 60)
            std.fmt.bufPrint(buf, "{s} finished", .{agent}) catch ""
        else if (secs < 3600)
            std.fmt.bufPrint(buf, "{s} finished after {d} min", .{ agent, @divFloor(secs, 60) }) catch ""
        else
            std.fmt.bufPrint(buf, "{s} finished after {d} h {d} min", .{ agent, @divFloor(secs, 3600), @divFloor(@mod(secs, 3600), 60) }) catch "",
    };
}

pub const Queue = struct {
    items: [capacity]Item = undefined,
    len: usize = 0,
    next_id: u64 = 1,

    /// Adds a card, newest first. A second card for the same tab replaces the first, but "finished" never hides a question. The oldest goes when 8 wait.
    /// Returns the card's id, or null for a finished card that finds only questions in a full queue.
    pub fn push(self: *Queue, win: u64, tab: u64, pane: u64, kind: Kind, title: []const u8, line: []const u8) ?u64 {
        _ = self.dropKind(win, tab, if (kind == .finished) .finished else null);
        // The oldest finished card makes room first: a question that went would not come back.
        if (self.len == capacity) {
            var old = self.len - 1;
            while (old > 0 and self.items[old].kind != .finished) old -= 1;
            const done = self.items[old].kind == .finished;
            if (!done and kind == .finished) return null;
            self.removeAt(if (done) old else self.len - 1);
        }
        var i = self.len;
        while (i > 0) : (i -= 1) self.items[i] = self.items[i - 1];
        var it = Item{ .id = self.next_id, .win = win, .tab = tab, .pane = pane, .kind = kind };
        it.title_len = put(&it.title, title);
        it.line_len = put(&it.line, line);
        self.items[0] = it;
        self.len += 1;
        self.next_id += 1;
        return it.id;
    }

    pub fn dropTab(self: *Queue, win: u64, tab: u64) void {
        _ = self.dropKind(win, tab, null);
    }

    /// Removes the card of a tab, only of `kind` when that is given. True when there was one.
    pub fn dropKind(self: *Queue, win: u64, tab: u64, kind: ?Kind) bool {
        const before = self.len;
        var i: usize = 0;
        while (i < self.len) {
            const it = &self.items[i];
            if (it.win == win and it.tab == tab and (kind == null or it.kind == kind.?)) self.removeAt(i) else i += 1;
        }
        return self.len != before;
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

    /// The cards of window `win` that show now, into `out`: those that need you, then the finished ones, each newest first.
    pub fn shown(self: *const Queue, win: u64, out: []Item) []Item {
        var n: usize = 0;
        for ([_]Kind{ .needs_you, .finished }) |k| for (self.items[0..self.len]) |it| {
            if (it.win != win or it.kind != k or n == out.len or n == visible) continue;
            out[n] = it;
            n += 1;
        };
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

test "needs you stays, finished 5 seconds, and what needs you is on top" {
    try std.testing.expectEqual(@as(?i64, null), Kind.needs_you.holdMs());
    try std.testing.expectEqual(@as(?i64, 5000), Kind.finished.holdMs());
    var q = Queue{};
    const a = q.push(1, 10, 0, .needs_you, "api", "").?;
    const b = q.push(1, 11, 0, .finished, "web", "").?;
    const c = q.push(1, 12, 0, .finished, "docs", "").?;
    var out: [3]Item = undefined;
    const s = q.shown(1, &out);
    try std.testing.expectEqual(@as(usize, 3), s.len);
    try std.testing.expectEqual([3]u64{ a, c, b }, [3]u64{ s[0].id, s[1].id, s[2].id });
    try std.testing.expect(q.remove(b));
    try std.testing.expect(!q.remove(b));
    // The answer removes the question's card and leaves a finished one.
    try std.testing.expect(!q.dropKind(1, 12, .needs_you));
    try std.testing.expect(q.dropKind(1, 10, .needs_you));
    try std.testing.expectEqual(@as(usize, 1), q.count(1));
}

test "the second line says what the agent asks or how long it worked" {
    var b: [120]u8 = undefined;
    try std.testing.expectEqualStrings("Claude asks: make this edit to ratelimit.go?", lineOf(&b, "Claude", .needs_you, "Make this edit to ratelimit.go?", 0));
    try std.testing.expectEqualStrings("Claude asks: API key?", lineOf(&b, "Claude", .needs_you, "API key?", 0));
    try std.testing.expectEqualStrings("Kiro needs your answer", lineOf(&b, "Kiro", .needs_you, "", 0));
    try std.testing.expectEqualStrings("Claude finished after 5 min", lineOf(&b, "Claude", .finished, "", 340));
    try std.testing.expectEqualStrings("Claude finished after 1 h 5 min", lineOf(&b, "Claude", .finished, "", 3900));
    try std.testing.expectEqualStrings("Claude finished", lineOf(&b, "Claude", .finished, "", 12));
}

test "a second card for a tab replaces the first, 8 at most wait, 3 show" {
    var q = Queue{};
    _ = q.push(1, 10, 0, .finished, "api", "");
    _ = q.push(1, 10, 0, .needs_you, "api", "");
    try std.testing.expectEqual(@as(usize, 1), q.count(1));
    for (0..12) |i| _ = q.push(1, 100 + i, 0, .finished, "t", "");
    try std.testing.expectEqual(@as(usize, 8), q.len);
    var out: [8]Item = undefined;
    try std.testing.expectEqual(@as(usize, 3), q.shown(1, &out).len);
    try std.testing.expectEqual(@as(usize, 5), q.hidden(1));
    try std.testing.expectEqual(@as(usize, 0), q.shown(2, &out).len);
}

test "a full queue gives up a finished card before a question" {
    var q = Queue{};
    for (0..capacity) |i| _ = q.push(1, i, 0, if (i == 3) .finished else .needs_you, "t", "");
    _ = q.push(1, 20, 0, .needs_you, "new", "");
    try std.testing.expectEqual(capacity, q.len);
    for (q.items[0..q.len]) |it| try std.testing.expect(it.kind == .needs_you);
    try std.testing.expectEqual(0, q.items[q.len - 1].tab);
    try std.testing.expectEqual(null, q.push(1, 21, 0, .finished, "done", ""));
    try std.testing.expectEqual(capacity, q.len);
}

test "a pane that finishes keeps the card of another pane that waits" {
    var q = Queue{};
    _ = q.push(1, 5, 0, .needs_you, "a", "asks");
    _ = q.push(1, 5, 0, .finished, "a", "done");
    try std.testing.expectEqual(@as(usize, 2), q.count(1));
    _ = q.push(1, 5, 0, .needs_you, "a", "asks again");
    try std.testing.expectEqual(@as(usize, 1), q.count(1));
}

test "a long title is cut on a character boundary" {
    var q = Queue{};
    var long: [65]u8 = @splat('a');
    long[63] = 0xc3;
    long[64] = 0xa9;
    _ = q.push(1, 1, 0, .finished, &long, "");
    try std.testing.expectEqual(@as(u8, 63), q.items[0].title_len);
}
