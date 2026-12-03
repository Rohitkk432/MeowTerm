//! Finding files under the explorer's root (R5): the file list behind Go to File (⌘P), its fuzzy ranking,
//! and the walk the project search (`search.zig`) reads. A plain walk over libc, so it needs no `rg`; it runs
//! on a worker thread in the UI. Pure Zig.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");
const filetree = @import("filetree.zig");
const textfile = @import("textfile.zig");
const gitignore = @import("gitignore.zig");

/// Folders the walk never enters: build output and package caches that would drown the results.
pub const skip_dirs = [_][]const u8{ "node_modules", ".zig-cache", "zig-cache", ".build", "DerivedData", "Pods", "__pycache__", ".venv", "target" };

pub const max_depth = 14;

fn skipDir(name: []const u8) bool {
    if (filetree.isHidden(name)) return true;
    for (skip_dirs) |s| if (std.mem.eql(u8, s, name)) return true;
    return false;
}

pub const Index = struct {
    gpa: std.mem.Allocator,
    /// Paths relative to the root, owned.
    files: std.ArrayList([]u8) = .empty,
    /// The walk stopped at the limit.
    truncated: bool = false,

    pub fn deinit(self: *Index) void {
        for (self.files.items) |f| self.gpa.free(f);
        self.files.deinit(self.gpa);
    }
};

/// Every file under `root`, at most `limit`. Folders are walked in the listing's order, so the result is not sorted.
pub fn build(gpa: std.mem.Allocator, root: []const u8, limit: usize) Index {
    var idx = Index{ .gpa = gpa };
    var rules: std.ArrayList(gitignore.Rule) = .empty;
    defer {
        gitignore.freeRules(gpa, &rules, 0);
        rules.deinit(gpa);
    }
    // The repository's own excludes come first, so a `.gitignore` can override them.
    var ep: [std.fs.max_path_bytes]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&ep, "{s}/.git/info/exclude", .{root}, 0)) |p| {
        if (fsutil.readFile(gpa, p, 1 << 20)) |text| {
            defer gpa.free(text);
            gitignore.parse(gpa, &rules, text, "") catch {};
        }
    } else |_| {}
    walk(&idx, &rules, root, "", 0, limit) catch {};
    return idx;
}

fn walk(idx: *Index, rules: *std.ArrayList(gitignore.Rule), root: []const u8, rel: []const u8, depth: usize, limit: usize) !void {
    if (depth > max_depth) return;
    var dp: [std.fs.max_path_bytes]u8 = undefined;
    const dir = std.fmt.bufPrintSentinel(&dp, "{s}{s}{s}", .{ root, if (rel.len > 0) "/" else "", rel }, 0) catch return;
    // This folder's `.gitignore` applies to everything below it.
    const kept = rules.items.len;
    defer gitignore.freeRules(idx.gpa, rules, kept);
    var gp: [std.fs.max_path_bytes]u8 = undefined;
    if (std.fmt.bufPrintSentinel(&gp, "{s}/.gitignore", .{dir}, 0)) |p| {
        if (fsutil.readFile(idx.gpa, p, 1 << 20)) |text| {
            defer idx.gpa.free(text);
            gitignore.parse(idx.gpa, rules, text, rel) catch {};
        }
    } else |_| {}
    var names = fsutil.listDir(idx.gpa, dir);
    defer fsutil.freeNames(idx.gpa, &names);
    std.mem.sort([]u8, names.items, {}, nameLess);
    for (names.items) |name| {
        if (idx.files.items.len >= limit) {
            idx.truncated = true;
            return;
        }
        if (filetree.isHidden(name)) continue;
        var rb: [std.fs.max_path_bytes]u8 = undefined;
        const child = std.fmt.bufPrint(&rb, "{s}{s}{s}", .{ rel, if (rel.len > 0) "/" else "", name }) catch continue;
        var fp: [std.fs.max_path_bytes]u8 = undefined;
        const full = std.fmt.bufPrintSentinel(&fp, "{s}/{s}", .{ root, child }, 0) catch continue;
        const st = fsutil.stat(full) orelse continue;
        if (gitignore.ignored(rules.items, child, st.is_dir)) continue;
        if (st.is_dir) {
            if (skipDir(name)) continue;
            try walk(idx, rules, root, child, depth + 1, limit);
        } else {
            const copy = try idx.gpa.dupe(u8, child);
            idx.files.append(idx.gpa, copy) catch {
                idx.gpa.free(copy);
                return error.OutOfMemory;
            };
        }
    }
}

fn nameLess(_: void, a: []u8, b: []u8) bool {
    return filetree.naturalLess(a, b);
}

fn lower(c: u8) u8 {
    return std.ascii.toLower(c);
}

fn isWordStart(text: []const u8, i: usize) bool {
    if (i == 0) return true;
    const prev = text[i - 1];
    if (prev == '/' or prev == '-' or prev == '_' or prev == '.' or prev == ' ') return true;
    return std.ascii.isUpper(text[i]) and std.ascii.isLower(prev);
}

/// Each query character at a word start or next to the one before when it has one, else its first place (Kore `FuzzyMatch.greedy`).
fn greedy(query: []const u8, text: []const u8, from: usize, out: []u32) bool {
    var i = from;
    for (query, 0..) |q, k| {
        const lq = lower(q);
        var found: ?usize = null;
        var j = i;
        while (j < text.len) : (j += 1) {
            if (lower(text[j]) != lq) continue;
            if (found == null) found = j;
            if (isWordStart(text, j) or (k > 0 and j > 0 and out[k - 1] == j - 1)) {
                found = j;
                break;
            }
        }
        const at = found orelse return false;
        out[k] = @intCast(at);
        i = at + 1;
    }
    return true;
}

fn score(pos: []const u32, text: []const u8, name_start: usize) i32 {
    var sc: i32 = 0;
    var prev: i64 = -2;
    for (pos) |at| {
        if (@as(i64, at) == prev + 1) sc += 15;
        if (isWordStart(text, at)) sc += 10;
        if (at >= name_start) sc += 5;
        prev = at;
    }
    return sc * 4 - @as(i32, @intCast(@min(text.len, 100_000)));
}

pub const max_query = 64;

/// Kore's quick open match: the query's characters in order, any case, the file name alone first (+1000), then the
/// whole path. `marks` gets the byte offset of each matched character; the result is the score and how many. Null when
/// the letters do not all appear (or `query` is longer than `max_query`). Higher is better.
pub fn match(query: []const u8, path: []const u8, marks: *[max_query]u32) ?struct { score: i32, n: usize } {
    if (query.len == 0) return .{ .score = 0, .n = 0 };
    if (query.len > max_query) return null;
    const name_start = if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| i + 1 else 0;
    const out = marks[0..query.len];
    if (greedy(query, path, name_start, out)) return .{ .score = score(out, path, name_start) + 1000, .n = query.len };
    if (!greedy(query, path, 0, out)) return null;
    return .{ .score = score(out, path, name_start), .n = query.len };
}

/// Fuzzy score of `query` against a path, null when the letters do not all appear.
pub fn fuzzy(query: []const u8, path: []const u8) ?i32 {
    var marks: [max_query]u32 = undefined;
    return (match(query, path, &marks) orelse return null).score;
}

pub const Hit = struct { index: usize, score: i32 };

/// The best `top` files for `query`, best first. An empty query lists the first `top` in the index's order.
pub fn rank(gpa: std.mem.Allocator, idx: *const Index, query: []const u8, top: usize, out: *std.ArrayList(Hit)) !void {
    out.clearRetainingCapacity();
    for (idx.files.items, 0..) |f, i| {
        const s = fuzzy(query, f) orelse continue;
        if (query.len == 0) {
            if (out.items.len < top) try out.append(gpa, .{ .index = i, .score = 0 });
            continue;
        }
        try out.append(gpa, .{ .index = i, .score = s });
    }
    if (query.len == 0) return;
    std.mem.sort(Hit, out.items, {}, struct {
        fn lt(_: void, a: Hit, b: Hit) bool {
            return a.score > b.score or (a.score == b.score and a.index < b.index);
        }
    }.lt);
    if (out.items.len > top) out.shrinkRetainingCapacity(top);
}

// Tests

fn put(dir: []const u8, name: []const u8, body: []const u8) void {
    var b: [200]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = fsutil.writeAtomic(p, body);
}

fn del(dir: []const u8, name: []const u8) void {
    var b: [200]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = std.c.unlink(p);
}

test "fuzzy needs the letters in order and prefers the file name" {
    try std.testing.expect(fuzzy("xyz", "src/a.zig") == null);
    try std.testing.expect(fuzzy("", "anything").? == 0);
    const in_name = fuzzy("main", "src/main.zig").?;
    const scattered = fuzzy("main", "mod/ai/nested.zig").?;
    try std.testing.expect(in_name > scattered);
    // case does not matter
    try std.testing.expect(fuzzy("MAIN", "src/main.zig") != null);
}

test "match reports the matched characters, the file name first" {
    var marks: [max_query]u32 = undefined;
    const m = match("main", "src/main.zig", &marks).?;
    try std.testing.expectEqual(@as(usize, 4), m.n);
    try std.testing.expectEqualSlices(u32, &.{ 4, 5, 6, 7 }, marks[0..4]);
    // only in the directory part: positions fall before the name
    const d = match("sm", "src/model.zig", &marks).?;
    try std.testing.expectEqual(@as(u32, 0), marks[0]);
    try std.testing.expect(d.n == 2);
    // a camelCase hump counts as a word start
    try std.testing.expect(match("fb", "src/fooBar.zig", &marks).?.n == 2);
    try std.testing.expectEqual(@as(u32, 7), marks[1]);
    try std.testing.expect(match("zzz", "src/main.zig", &marks) == null);
}

test "rank orders by score and cuts to top" {
    const gpa = std.testing.allocator;
    var idx = Index{ .gpa = gpa };
    defer idx.deinit();
    for ([_][]const u8{ "docs/readme.md", "src/main.zig", "src/model/maintain.zig", "build.zig" }) |f| try idx.files.append(gpa, try gpa.dupe(u8, f));
    var out: std.ArrayList(Hit) = .empty;
    defer out.deinit(gpa);
    try rank(gpa, &idx, "main", 2, &out);
    try std.testing.expectEqual(@as(usize, 2), out.items.len);
    try std.testing.expectEqualStrings("src/main.zig", idx.files.items[out.items[0].index]);
    try rank(gpa, &idx, "", 3, &out);
    try std.testing.expectEqual(@as(usize, 3), out.items.len);
}

test "build skips hidden and package folders" {
    const gpa = std.testing.allocator;
    var db: [100]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-index-{d}", .{std.c.getpid()}, 0);
    _ = std.c.mkdir(root, 0o755);
    var sp: [120]u8 = undefined;
    const src = try std.fmt.bufPrintSentinel(&sp, "{s}/src", .{root}, 0);
    var np: [140]u8 = undefined;
    const nm = try std.fmt.bufPrintSentinel(&np, "{s}/node_modules", .{root}, 0);
    _ = std.c.mkdir(src, 0o755);
    _ = std.c.mkdir(nm, 0o755);
    put(src, "a.zig", "const x = 1;\n");
    put(src, "bin.dat", "ab\x00needle");
    put(nm, "dep.js", "needle");
    put(root, "top.txt", "no match");
    put(root, ".gitignore", "ignored.txt\ngen/\n");
    put(root, "ignored.txt", "needle");
    var gp2: [140]u8 = undefined;
    const gen = try std.fmt.bufPrintSentinel(&gp2, "{s}/gen", .{root}, 0);
    _ = std.c.mkdir(gen, 0o755);
    put(gen, "out.txt", "needle");
    defer {
        del(root, ".gitignore");
        del(root, "ignored.txt");
        del(gen, "out.txt");
        _ = std.c.rmdir(gen);
        del(src, "a.zig");
        del(src, "bin.dat");
        del(nm, "dep.js");
        del(root, "top.txt");
        _ = std.c.rmdir(src);
        _ = std.c.rmdir(nm);
        _ = std.c.rmdir(root);
    }
    var idx = build(gpa, root, 100);
    defer idx.deinit();
    try std.testing.expectEqual(@as(usize, 4), idx.files.items.len); // .gitignore, src/a.zig, src/bin.dat, top.txt: ignored.txt and gen/ are not listed
    var capped = build(gpa, root, 2);
    defer capped.deinit();
    try std.testing.expect(capped.truncated);
}
