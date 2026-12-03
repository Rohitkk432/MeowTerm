//! The recent folders list (R1): newest first, each folder once, at most `limit`. Kept in
//! `state.json` in the support folder, not in the config file. The Welcome window and the Dock
//! menu (later phases) read it.
const std = @import("std");

pub const limit = 20;

const State = struct { recent_folders: []const []const u8 = &.{} };

/// `existing` (the text of state.json, or empty) with `path` moved to the front. The caller frees the result.
pub fn add(gpa: std.mem.Allocator, existing: []const u8, path: []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const old: []const []const u8 = if (existing.len == 0) &.{} else blk: {
        const st = std.json.parseFromSliceLeaky(State, a, existing, .{ .ignore_unknown_fields = true }) catch break :blk &.{};
        break :blk st.recent_folders;
    };
    var names: std.ArrayList([]const u8) = .empty;
    try names.append(a, path);
    for (old) |p| {
        if (names.items.len >= limit) break;
        if (!std.mem.eql(u8, p, path)) try names.append(a, p);
    }
    return std.json.Stringify.valueAlloc(gpa, State{ .recent_folders = names.items }, .{ .whitespace = .indent_2 });
}

/// Files shown in one window: `path` goes to the front, once, and the list keeps `file_limit`.
pub const file_limit = 20;

pub fn remember(gpa: std.mem.Allocator, names: *std.ArrayList([]u8), path: []const u8) !void {
    const copy = try gpa.dupe(u8, path);
    errdefer gpa.free(copy);
    var i: usize = 0;
    while (i < names.items.len) {
        if (std.mem.eql(u8, names.items[i], path)) gpa.free(names.orderedRemove(i)) else i += 1;
    }
    try names.insert(gpa, 0, copy);
    while (names.items.len > file_limit) gpa.free(names.pop().?);
}

/// `existing` with the list emptied (the Open Recent menu's Clear Menu). The caller frees the result.
pub fn clear(gpa: std.mem.Allocator) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, State{}, .{ .whitespace = .indent_2 });
}

/// The folders in `text`, newest first. Strings live in `arena`.
pub fn list(arena: std.mem.Allocator, text: []const u8) []const []const u8 {
    if (text.len == 0) return &.{};
    // alloc_always: without it the strings point into `text`, which callers free (Welcome, Open Recent).
    const st = std.json.parseFromSliceLeaky(State, arena, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return &.{};
    return st.recent_folders;
}

test "clear leaves an empty list" {
    const gpa = std.testing.allocator;
    const text = try clear(gpa);
    defer gpa.free(text);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    try std.testing.expectEqual(@as(usize, 0), list(arena.allocator(), text).len);
}

test "newest first, each folder once, capped" {
    const gpa = std.testing.allocator;
    var text: []u8 = try gpa.dupe(u8, "");
    defer gpa.free(text);
    for ([_][]const u8{ "/a", "/b", "/c", "/a" }) |p| {
        const next = try add(gpa, text, p);
        gpa.free(text);
        text = next;
    }
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const got = list(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqualStrings("/a", got[0]);
    try std.testing.expectEqualStrings("/c", got[1]);
    try std.testing.expectEqualStrings("/b", got[2]);
    var i: usize = 0;
    while (i < 30) : (i += 1) {
        var nb: [16]u8 = undefined;
        const next = try add(gpa, text, try std.fmt.bufPrint(&nb, "/f{d}", .{i}));
        gpa.free(text);
        text = next;
    }
    try std.testing.expectEqual(@as(usize, limit), list(arena.allocator(), text).len);
    try std.testing.expectEqualStrings("/f29", list(arena.allocator(), text)[0]);
}

test "a damaged file starts a new list" {
    const gpa = std.testing.allocator;
    const out = try add(gpa, "not json", "/x");
    defer gpa.free(out);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    try std.testing.expectEqual(@as(usize, 1), list(arena.allocator(), out).len);
}

/// Up and Down on the Welcome window's list (M19): no row lit yet, Down lights the first and Up the
/// last; the ends stop. `dir` is -1 or 1.
pub fn step(cur: ?usize, count: usize, dir: i32) ?usize {
    if (count == 0) return null;
    const c = cur orelse return if (dir > 0) 0 else count - 1;
    if (dir > 0) return @min(c + 1, count - 1);
    return if (c == 0) 0 else c - 1;
}

/// The Welcome window's vertical layout: the header is centred, so only
/// y values and the hugging button width are needed.
pub const WelcomeLayout = struct {
    mark_y: f64,
    title_y: f64,
    subtitle_y: f64,
    button_y: f64,
    recent_y: f64,
    rows_y: f64,
};

pub fn welcomeLayout() WelcomeLayout {
    const look = @import("../ui/look.zig");
    const W = look.welcome;
    const top = W.titlebar + W.pad_v;
    const title = top + W.mark + W.mark_gap;
    const sub = title + W.title_h + W.title_gap;
    const btn = sub + W.line_h + W.gap;
    return .{
        .mark_y = top,
        .title_y = title,
        .subtitle_y = sub,
        .button_y = btn,
        .recent_y = btn + W.button_h + W.gap,
        .rows_y = btn + W.button_h + W.gap + W.recent_head_h + W.recent_head_gap,
    };
}

/// The left edge of an item `item_w` wide centred in `box_w`.
pub fn centredX(box_w: f64, item_w: f64) f64 {
    return @floor((box_w - item_w) / 2);
}

/// Width of the Open Folder button: it hugs the symbol, a gap, the label and 12 across each side.
pub fn welcomeButtonW(label_w: f64) f64 {
    const W = @import("../ui/look.zig").welcome;
    return W.button_pad_x + W.button_icon_box + W.button_icon_gap + label_w + W.button_pad_x;
}

/// Height of the Welcome window for `count` recent folders: The reference design's padding, mark, title, line,
/// button, then up to 5 rows (Metrics.swift:46-62), never under the minimum.
pub fn welcomeHeight(count: usize) f64 {
    const look = @import("../ui/look.zig");
    const W = look.welcome;
    const shown: f64 = @floatFromInt(@min(count, W.recent_rows));
    var h = welcomeLayout().button_y + W.button_h + W.pad_v;
    if (count > 0) h += W.gap + W.recent_head_h + W.recent_head_gap + shown * W.recent_pitch - look.space.xs;
    return @max(h, W.titlebar + W.min_h);
}

test "the Welcome header is centred and its gaps are the reference design's" {
    const l = welcomeLayout();
    try std.testing.expectEqual(@as(f64, 16), l.title_y - l.mark_y - 56);
    try std.testing.expectEqual(@as(f64, 6), l.subtitle_y - l.title_y - 36);
    try std.testing.expectEqual(@as(f64, 28), l.button_y - l.subtitle_y - 16);
    // the reference design keeps a 28 pt title bar above the content: the mark starts 28 + 48 down, one row gives 388, the height of the reference design's capture.
    try std.testing.expectEqual(@as(f64, 76), l.mark_y);
    try std.testing.expectEqual(@as(f64, 388), welcomeHeight(1));
    try std.testing.expectEqual(@as(f64, 100), centredX(480, 280));
    try std.testing.expectEqual(@as(f64, 12 * 2 + 16 + 10), welcomeButtonW(52) - 52);
}

test "arrow keys move through the recent list and stop at the ends" {
    try std.testing.expectEqual(@as(?usize, null), step(null, 0, 1));
    try std.testing.expectEqual(@as(?usize, 0), step(null, 3, 1));
    try std.testing.expectEqual(@as(?usize, 2), step(null, 3, -1));
    try std.testing.expectEqual(@as(?usize, 1), step(0, 3, 1));
    try std.testing.expectEqual(@as(?usize, 2), step(2, 3, 1));
    try std.testing.expectEqual(@as(?usize, 0), step(0, 3, -1));
    try std.testing.expectEqual(@as(?usize, 1), step(2, 3, -1));
}

test "the Welcome window grows with its recents up to five rows" {
    try std.testing.expect(welcomeHeight(0) >= 360);
    try std.testing.expect(welcomeHeight(5) > welcomeHeight(1));
    try std.testing.expectEqual(welcomeHeight(5), welcomeHeight(12));
}

test "remember puts a file first, once, and keeps twenty" {
    const gpa = std.testing.allocator;
    var l: std.ArrayList([]u8) = .empty;
    defer {
        for (l.items) |p| gpa.free(p);
        l.deinit(gpa);
    }
    try remember(gpa, &l, "/a");
    try remember(gpa, &l, "/b");
    try remember(gpa, &l, "/a");
    try std.testing.expectEqual(@as(usize, 2), l.items.len);
    try std.testing.expectEqualStrings("/a", l.items[0]);
    var i: usize = 0;
    while (i < 25) : (i += 1) {
        var b: [8]u8 = undefined;
        try remember(gpa, &l, try std.fmt.bufPrint(&b, "/f{d}", .{i}));
    }
    try std.testing.expectEqual(@as(usize, file_limit), l.items.len);
    try std.testing.expectEqualStrings("/f24", l.items[0]);
}

test "listed folders do not point into the text, which callers free" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var text = "{\"recent_folders\":[\"/a/b\",\"/c\"]}".*;
    const got = list(arena.allocator(), &text);
    @memset(&text, 'x');
    try std.testing.expectEqualStrings("/a/b", got[0]);
    try std.testing.expectEqualStrings("/c", got[1]);
}
