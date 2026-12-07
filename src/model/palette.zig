//! The ranking behind the command palette (⌘K): tabs, actions and recent chats in one list. Pure Zig.
//! Each kind forms a group. A group is capped, and groups are ordered by their best match, so the first row is the
//! best result overall. An empty query keeps the fixed order: tabs, actions, chats.
const std = @import("std");
const fileindex = @import("fileindex.zig");

pub const Kind = enum { tab, action, history, artifact };

pub const Item = struct {
    kind: Kind,
    title: []const u8,
    /// The secondary line: the agent, folder and state of a tab; the agent, folder and age of a chat.
    detail: []const u8 = "",
    /// The shortcut of an action.
    key: []const u8 = "",
    /// A tab id, an action code or an index into the chats of the palette, by kind.
    id: usize = 0,
};

pub const Hit = struct { item: usize, score: i32 };

pub const group_cap = [_]usize{ 8, 8, 6, 6 };
const kinds = [_]Kind{ .tab, .action, .history, .artifact };

/// What a match on the secondary line is worth against one on the title.
const detail_penalty: i32 = 800;

pub fn sectionName(k: Kind) []const u8 {
    return switch (k) {
        .tab => "Tabs",
        .action => "Actions",
        .history => "History",
        .artifact => "Artifacts",
    };
}

/// The query without its spaces, in `buf` (as Go to File does).
pub fn compact(query: []const u8, buf: []u8) []const u8 {
    var n: usize = 0;
    for (query) |c| if (c != ' ' and c != '\t' and n < buf.len) {
        buf[n] = c;
        n += 1;
    };
    return buf[0..n];
}

fn score(needle: []const u8, it: Item) ?i32 {
    const t = fileindex.fuzzy(needle, it.title);
    const d: ?i32 = if (it.detail.len > 0) (if (fileindex.fuzzy(needle, it.detail)) |s| s - detail_penalty else null) else null;
    if (t) |a| return if (d) |b| @max(a, b) else a;
    return d;
}

/// Fills `out` with the rows to show, group by group, best first inside each group.
pub fn rank(gpa: std.mem.Allocator, items: []const Item, query: []const u8, out: *std.ArrayList(Hit)) !void {
    out.clearRetainingCapacity();
    var nb: [fileindex.max_query]u8 = undefined;
    const needle = compact(query, &nb);
    var best: [3]i32 = .{ std.math.minInt(i32), std.math.minInt(i32), std.math.minInt(i32) };
    var first: [3]usize = undefined;
    var counts: [3]usize = .{ 0, 0, 0 };
    // Group by group into `out`; remember where each group starts so the groups can be put in order afterwards.
    var start: [3]usize = undefined;
    for (kinds, 0..) |k, gi| {
        start[gi] = out.items.len;
        for (items, 0..) |it, i| {
            if (it.kind != k) continue;
            const s = if (needle.len == 0) 0 else (score(needle, it) orelse continue);
            try out.append(gpa, .{ .item = i, .score = s });
        }
        const slice = out.items[start[gi]..];
        if (needle.len > 0) std.mem.sort(Hit, slice, {}, struct {
            fn lt(_: void, a: Hit, b: Hit) bool {
                return a.score > b.score or (a.score == b.score and a.item < b.item);
            }
        }.lt);
        counts[gi] = @min(slice.len, group_cap[gi]);
        if (slice.len > 0) best[gi] = slice[0].score;
        out.shrinkRetainingCapacity(start[gi] + counts[gi]);
    }
    if (needle.len == 0) return;
    // Groups by best score; a tie keeps the fixed order.
    for (0..3) |i| first[i] = i;
    std.mem.sort(usize, &first, best, struct {
        fn lt(b: [3]i32, x: usize, y: usize) bool {
            return b[x] > b[y] or (b[x] == b[y] and x < y);
        }
    }.lt);
    var sorted: std.ArrayList(Hit) = .empty;
    defer sorted.deinit(gpa);
    for (first) |gi| try sorted.appendSlice(gpa, out.items[start[gi]..][0..counts[gi]]);
    out.clearRetainingCapacity();
    try out.appendSlice(gpa, sorted.items);
}

test "an empty query lists tabs, actions and chats in that order, capped" {
    const gpa = std.testing.allocator;
    var items: std.ArrayList(Item) = .empty;
    defer items.deinit(gpa);
    try items.append(gpa, .{ .kind = .history, .title = "Write release checklist" });
    for (0..10) |i| try items.append(gpa, .{ .kind = .tab, .title = "tab", .id = i });
    try items.append(gpa, .{ .kind = .action, .title = "New Tab", .key = "\u{2318}T" });
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rank(gpa, items.items, "", &out);
    try std.testing.expectEqual(@as(usize, 8 + 1 + 1), out.items.len);
    try std.testing.expectEqual(Kind.tab, items.items[out.items[0].item].kind);
    try std.testing.expectEqual(Kind.action, items.items[out.items[8].item].kind);
    try std.testing.expectEqual(Kind.history, items.items[out.items[9].item].kind);
}

test "the group with the best match comes first, and spaces in the query are ignored" {
    const gpa = std.testing.allocator;
    const items = [_]Item{
        .{ .kind = .tab, .title = "scratch", .detail = "Kiro \u{b7} docs \u{b7} Idle" },
        .{ .kind = .tab, .title = "release-notes", .detail = "Kiro \u{b7} docs \u{b7} Idle" },
        .{ .kind = .action, .title = "Open Themes" },
        .{ .kind = .action, .title = "Reload Tab", .key = "\u{2318}R" },
        .{ .kind = .history, .title = "Write release checklist", .detail = "Claude \u{b7} infra \u{b7} 3d" },
    };
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rank(gpa, &items, "rel", &out);
    // "rel" is in no tab's first letters but is the start of "release-notes", "Reload Tab" and the chat title.
    try std.testing.expect(out.items.len >= 3);
    try std.testing.expect(out.items[0].item == 1 or out.items[0].item == 3);
    try rank(gpa, &items, "open th", &out);
    try std.testing.expectEqual(@as(usize, 2), out.items[0].item);
    try rank(gpa, &items, "zzzz", &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}

test "a match on the secondary line ranks below one on the title" {
    const gpa = std.testing.allocator;
    const items = [_]Item{
        .{ .kind = .tab, .title = "build", .detail = "Claude \u{b7} docs \u{b7} Idle" },
        .{ .kind = .tab, .title = "docs", .detail = "" },
    };
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rank(gpa, &items, "docs", &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqual(@as(usize, 1), out.items[0].item);
}
