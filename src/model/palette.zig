//! The ranking behind the command palette (⌘K): tabs, actions and recent chats in one list. Pure Zig.
//! Rows form groups. A group is capped, and groups are ordered by their best match, so the first row is the best result
//! overall. An empty query keeps the fixed order: the tabs that need you, the other tabs, actions, chats, folders. Rows of
//! Settings stand among the actions, and only once something is typed.
const std = @import("std");
const fileindex = @import("fileindex.zig");

pub const Kind = enum { tab, action, history, folder, setting };

/// What the chips under the field narrow the list to (round 2, 3f-A). `all` is the plain palette.
pub const Scope = enum {
    all,
    tabs,
    actions,
    folders,
    needs,

    pub fn label(self: Scope) []const u8 {
        return switch (self) {
            .all => "All",
            .tabs => "Tabs @",
            .actions => "Actions >",
            .folders => "Folders /",
            .needs => "Needs you",
        };
    }

    /// The next chip, for the Tab key.
    pub fn next(self: Scope) Scope {
        return switch (self) {
            .all => .tabs,
            .tabs => .actions,
            .actions => .folders,
            .folders => .needs,
            .needs => .all,
        };
    }

    fn takes(self: Scope, it: Item) bool {
        return switch (self) {
            .all => true,
            .tabs => it.kind == .tab,
            .actions => it.kind == .action or it.kind == .setting,
            .folders => it.kind == .folder,
            .needs => it.kind == .tab and it.state == .needs_you,
        };
    }
};

/// A leading `@`, `>` or `/` picks a scope; the rest of the text is the query. Only the first character counts.
pub fn prefixScope(text: []const u8) ?struct { scope: Scope, rest: []const u8 } {
    if (text.len == 0) return null;
    const sc: Scope = switch (text[0]) {
        '@' => .tabs,
        '>' => .actions,
        '/' => .folders,
        else => return null,
    };
    return .{ .scope = sc, .rest = std.mem.trimStart(u8, text[1..], " ") };
}

/// What an agent tab is doing, for the state shown in a palette row and for typing a state's name to find those tabs.
pub const State = enum {
    none,
    needs_you,
    working,
    done,
    idle,

    fn word(self: State) []const u8 {
        return switch (self) {
            .none => "",
            .needs_you => "needsyou",
            .working => "working",
            .done => "done",
            .idle => "idle",
        };
    }
};

/// A query of at least 3 letters that starts the state's name ("nee", "needs", "work") matches the tabs in that state.
fn stateMatch(needle: []const u8, st: State) bool {
    if (st == .none or needle.len < 3) return false;
    const w = st.word();
    if (needle.len > w.len) return false;
    return std.ascii.eqlIgnoreCase(needle, w[0..needle.len]);
}

pub const Item = struct {
    kind: Kind,
    title: []const u8,
    /// The small second line: the folder of a tab or a chat, the page of a setting.
    detail: []const u8 = "",
    /// Words that find the row but are not drawn: the agent and the login of a tab, the old name of an action.
    also: []const u8 = "",
    /// At the right end: the shortcut of an action or a tab, the age of a chat.
    key: []const u8 = "",
    /// A tab id, an action code, or an index into the chats, folders or settings, by kind.
    id: usize = 0,
    /// The agent state of a tab (the row shows its logo and a dot); `none` for everything else.
    state: State = .none,
};

/// Score of a state-name match: above any fuzzy match on a title.
const state_score: i32 = 1_000_000;

pub const Hit = struct { item: usize, score: i32 };

/// The groups in their fixed order.
pub const Group = enum { needs_you, tabs, actions, chats, folders };
const group_n = @typeInfo(Group).@"enum".field_names.len;
/// The most rows of each group while nothing is typed, and while something is.
const caps_empty = [group_n]usize{ 8, 8, 8, 6, 6 };
const caps_typed = [group_n]usize{ 8, 8, 12, 6, 6 };

pub fn groupOf(it: Item) Group {
    return switch (it.kind) {
        .tab => if (it.state == .needs_you) .needs_you else .tabs,
        .action, .setting => .actions,
        .history => .chats,
        .folder => .folders,
    };
}

/// A narrowed list shows this many rows of its one group.
const scoped_cap: usize = 200;

/// What a match on the secondary line is worth against one on the title.
const detail_penalty: i32 = 800;

pub fn sectionName(g: Group, typed: bool) []const u8 {
    return switch (g) {
        .needs_you => "Needs you",
        .tabs => if (typed) "Tabs" else "Recent tabs",
        .actions => "Actions",
        .chats => "Chats",
        .folders => "Folders",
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
    if (it.kind == .tab and stateMatch(needle, it.state)) return state_score;
    var best: ?i32 = fileindex.fuzzy(needle, it.title);
    for ([_][]const u8{ it.detail, it.also }) |text| {
        if (text.len == 0) continue;
        const d = (fileindex.fuzzy(needle, text) orelse continue) - detail_penalty;
        best = if (best) |b| @max(b, d) else d;
    }
    return best;
}

/// Fills `out` with the rows to show, group by group, best first inside each group.
pub fn rank(gpa: std.mem.Allocator, items: []const Item, query: []const u8, out: *std.ArrayList(Hit)) !void {
    return rankIn(gpa, items, .all, query, out);
}

/// `rank` for one scope: only the items the chip takes, capped only to keep the list finite.
pub fn rankIn(gpa: std.mem.Allocator, items: []const Item, scope: Scope, query: []const u8, out: *std.ArrayList(Hit)) !void {
    out.clearRetainingCapacity();
    var nb: [fileindex.max_query]u8 = undefined;
    const needle = compact(query, &nb);
    var best: [group_n]i32 = @splat(std.math.minInt(i32));
    var counts: [group_n]usize = @splat(0);
    // Group by group into `out`; remember where each group starts so the groups can be put in order afterwards.
    var start: [group_n]usize = undefined;
    for (0..group_n) |gi| {
        start[gi] = out.items.len;
        for (items, 0..) |it, i| {
            if (@backingInt(groupOf(it)) != gi or !scope.takes(it)) continue;
            if (needle.len == 0 and it.kind == .setting and scope == .all) continue;
            const s = if (needle.len == 0) 0 else (score(needle, it) orelse continue);
            try out.append(gpa, .{ .item = i, .score = s });
        }
        const slice = out.items[start[gi]..];
        if (needle.len > 0) std.mem.sort(Hit, slice, {}, struct {
            fn lt(_: void, a: Hit, b: Hit) bool {
                return a.score > b.score or (a.score == b.score and a.item < b.item);
            }
        }.lt);
        counts[gi] = @min(slice.len, if (scope != .all) scoped_cap else if (needle.len == 0) caps_empty[gi] else caps_typed[gi]);
        if (slice.len > 0) best[gi] = slice[0].score;
        out.shrinkRetainingCapacity(start[gi] + counts[gi]);
    }
    if (needle.len == 0) return;
    // Groups by best score; a tie keeps the fixed order.
    var order: [group_n]usize = undefined;
    for (&order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, &order, best, struct {
        fn lt(b: [group_n]i32, x: usize, y: usize) bool {
            return b[x] > b[y] or (b[x] == b[y] and x < y);
        }
    }.lt);
    var sorted: std.ArrayList(Hit) = .empty;
    defer sorted.deinit(gpa);
    for (order) |gi| try sorted.appendSlice(gpa, out.items[start[gi]..][0..counts[gi]]);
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

test "typing a state's name finds the tabs in that state first" {
    const gpa = std.testing.allocator;
    const items = [_]Item{
        .{ .kind = .tab, .title = "needs-docs", .state = .idle },
        .{ .kind = .tab, .title = "auth", .state = .needs_you },
        .{ .kind = .tab, .title = "orders", .state = .working },
        .{ .kind = .tab, .title = "shell" },
    };
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rank(gpa, &items, "needs", &out);
    try std.testing.expectEqual(@as(usize, 1), out.items[0].item);
    try rank(gpa, &items, "Work", &out);
    try std.testing.expectEqual(@as(usize, 2), out.items[0].item);
    try std.testing.expect(!stateMatch("ne", .needs_you));
    try std.testing.expect(!stateMatch("needsyoux", .needs_you));
}

test "a prefix picks the scope and the rest is the query" {
    try std.testing.expectEqual(Scope.tabs, prefixScope("@ rev").?.scope);
    try std.testing.expectEqualStrings("rev", prefixScope("@ rev").?.rest);
    try std.testing.expectEqual(Scope.actions, prefixScope(">new").?.scope);
    try std.testing.expectEqual(Scope.folders, prefixScope("/").?.scope);
    try std.testing.expect(prefixScope("rev") == null);
    try std.testing.expect(prefixScope("") == null);
    try std.testing.expectEqual(Scope.all, Scope.needs.next());
}

test "a scope lists only what its chip takes" {
    const gpa = std.testing.allocator;
    const items = [_]Item{
        .{ .kind = .tab, .title = "api", .state = .needs_you },
        .{ .kind = .tab, .title = "web", .state = .idle },
        .{ .kind = .action, .title = "New Tab" },
        .{ .kind = .folder, .title = "acme-api", .detail = "~/acme-api" },
    };
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rankIn(gpa, &items, .all, "", &out);
    try std.testing.expectEqual(@as(usize, 4), out.items.len);
    try rankIn(gpa, &items, .needs, "", &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectEqual(@as(usize, 0), out.items[0].item);
    try rankIn(gpa, &items, .folders, "acme", &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
    try std.testing.expectEqual(@as(usize, 3), out.items[0].item);
    try rankIn(gpa, &items, .actions, "", &out);
    try std.testing.expectEqual(@as(usize, 1), out.items.len);
}

test "settings are found by typing, under their page and among the actions" {
    const gpa = std.testing.allocator;
    const items = [_]Item{
        .{ .kind = .action, .title = "Split right" },
        .{ .kind = .setting, .title = "Split panes: dim unfocused", .detail = "Settings \u{203A} Tabs & sidebar" },
        .{ .kind = .history, .title = "Split the settings page model" },
        .{ .kind = .tab, .title = "api", .state = .needs_you, .also = "Claude" },
        .{ .kind = .tab, .title = "web" },
    };
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rank(gpa, &items, "", &out);
    // The tab that needs you leads, and the setting is not listed.
    try std.testing.expectEqual(@as(usize, 4), out.items.len);
    try std.testing.expectEqual(@as(usize, 3), out.items[0].item);
    try rank(gpa, &items, "split", &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
    try std.testing.expectEqual(Group.actions, groupOf(items[out.items[0].item]));
    try std.testing.expectEqual(Group.actions, groupOf(items[out.items[1].item]));
    // A word that is not drawn still finds the row.
    try rank(gpa, &items, "claude", &out);
    try std.testing.expectEqual(@as(usize, 3), out.items[0].item);
}
