//! Pure rules for the agent inbox and the title-row count: which group an agent belongs to, how the groups are ordered,
//! and the words of the status chip. No UI, no clock: callers pass `now`.
const std = @import("std");

/// The inbox lists these in this order.
pub const Group = enum { needs_you, done, working, idle };

pub const group_count = 4;

/// An agent that finished a turn this recently (seconds) and waits idle counts as Done, not Idle.
pub const done_window_s: i64 = 30 * 60;

pub const Input = struct {
    needs_you: bool,
    working: bool,
    /// When the last turn ended; 0 when none ended since the agent attached.
    finished_at: i64,
};

pub fn classify(in: Input, now: i64) Group {
    if (in.needs_you) return .needs_you;
    if (in.working) return .working;
    if (in.finished_at > 0 and now - in.finished_at <= done_window_s) return .done;
    return .idle;
}

pub fn groupName(g: Group) []const u8 {
    return switch (g) {
        .needs_you => "Needs you",
        .done => "Done",
        .working => "Working",
        .idle => "Idle",
    };
}

/// One row of the inbox. The inbox keeps the rows sorted by group, then by the time the state began (older first for
/// Needs you, so the agent that has waited longest comes first; newer first elsewhere).
pub const Row = struct {
    group: Group,
    /// When the state began (seconds); 0 when unknown.
    since: i64,
    /// Index back to the caller's own record.
    ref: usize,
};

pub fn rowBefore(_: void, a: Row, b: Row) bool {
    if (a.group != b.group) return @intFromEnum(a.group) < @intFromEnum(b.group);
    if (a.group == .needs_you) {
        // Unknown time sorts last.
        if (a.since == 0 or b.since == 0) return a.since != 0 and b.since == 0;
        return a.since < b.since;
    }
    return a.since > b.since;
}

pub const Counts = struct {
    working: usize = 0,
    needs_you: usize = 0,

    pub fn any(self: Counts) bool {
        return self.working + self.needs_you > 0;
    }
};

/// "2 working · 1 needs you" with zero parts left out; empty when nothing runs. `short` gives "2 · 1".
pub fn statusText(buf: []u8, c: Counts, short: bool) []const u8 {
    if (!c.any()) return "";
    if (short) {
        if (c.working > 0 and c.needs_you > 0) return std.fmt.bufPrint(buf, "{d} \u{b7} {d}", .{ c.working, c.needs_you }) catch "";
        return std.fmt.bufPrint(buf, "{d}", .{c.working + c.needs_you}) catch "";
    }
    if (c.working > 0 and c.needs_you > 0) return std.fmt.bufPrint(buf, "{d} working \u{b7} {d} needs you", .{ c.working, c.needs_you }) catch "";
    if (c.needs_you > 0) return std.fmt.bufPrint(buf, "{d} needs you", .{c.needs_you}) catch "";
    return std.fmt.bufPrint(buf, "{d} working", .{c.working}) catch "";
}

/// The left count of the status bar: "1 agent working", "3 agents working"; empty for none.
pub fn workingText(buf: []u8, n: usize) []const u8 {
    if (n == 0) return "";
    return std.fmt.bufPrint(buf, "{d} {s} working", .{ n, if (n == 1) "agent" else "agents" }) catch "";
}

/// The right block of the status bar: "1 needs you"; empty for none.
pub fn needsText(buf: []u8, n: usize) []const u8 {
    if (n == 0) return "";
    return std.fmt.bufPrint(buf, "{d} needs you", .{n}) catch "";
}

test "status bar texts name the count and leave out zero" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("", workingText(&b, 0));
    try std.testing.expectEqualStrings("1 agent working", workingText(&b, 1));
    try std.testing.expectEqualStrings("3 agents working", workingText(&b, 3));
    try std.testing.expectEqualStrings("", needsText(&b, 0));
    try std.testing.expectEqualStrings("2 needs you", needsText(&b, 2));
}

test "classify puts needs-you first, then working, done, idle" {
    try std.testing.expectEqual(Group.needs_you, classify(.{ .needs_you = true, .working = true, .finished_at = 0 }, 100));
    try std.testing.expectEqual(Group.working, classify(.{ .needs_you = false, .working = true, .finished_at = 0 }, 100));
    try std.testing.expectEqual(Group.done, classify(.{ .needs_you = false, .working = false, .finished_at = 90 }, 100));
    try std.testing.expectEqual(Group.idle, classify(.{ .needs_you = false, .working = false, .finished_at = 0 }, 100));
    try std.testing.expectEqual(Group.idle, classify(.{ .needs_you = false, .working = false, .finished_at = 100 }, 100 + done_window_s + 1));
}

test "rows sort by group, longest wait first for needs-you" {
    var rows = [_]Row{
        .{ .group = .idle, .since = 5, .ref = 0 },
        .{ .group = .needs_you, .since = 50, .ref = 1 },
        .{ .group = .working, .since = 10, .ref = 2 },
        .{ .group = .needs_you, .since = 20, .ref = 3 },
        .{ .group = .done, .since = 7, .ref = 4 },
    };
    std.mem.sort(Row, &rows, {}, rowBefore);
    const want = [_]usize{ 3, 1, 4, 2, 0 };
    for (rows, want) |r, w| try std.testing.expectEqual(w, r.ref);
}

test "status text hides zero parts and the chip when nothing runs" {
    var b: [48]u8 = undefined;
    try std.testing.expectEqualStrings("", statusText(&b, .{}, false));
    try std.testing.expectEqualStrings("2 working", statusText(&b, .{ .working = 2 }, false));
    try std.testing.expectEqualStrings("1 needs you", statusText(&b, .{ .needs_you = 1 }, false));
    try std.testing.expectEqualStrings("4 working \u{b7} 1 needs you", statusText(&b, .{ .working = 4, .needs_you = 1 }, false));
    try std.testing.expectEqualStrings("4 \u{b7} 1", statusText(&b, .{ .working = 4, .needs_you = 1 }, true));
    try std.testing.expectEqualStrings("3", statusText(&b, .{ .working = 3 }, true));
}
