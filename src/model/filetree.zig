//! The explorer's tree model (R5, after Kore's `FilesStore.swift`): the folder the window belongs to, which
//! folders are open, and the visible rows in order. `.git` and Finder's litter are hidden; other dotfiles
//! show (Kore: "VS Code's files.exclude"). Folders come first, names in natural order. A folder is read
//! when it is first opened. Pure Zig over libc; the view only draws `rows` and calls `toggle`.
const std = @import("std");
const fsutil = @import("../agent/fsutil.zig");

pub const hidden_names = [_][]const u8{ ".git", ".DS_Store", ".svn", ".hg" };

pub fn isHidden(name: []const u8) bool {
    for (hidden_names) |h| if (std.mem.eql(u8, name, h)) return true;
    return false;
}

pub const Entry = struct { name: []u8, is_dir: bool };

pub const Row = struct {
    /// Absolute path. Valid until the tree changes.
    path: []const u8,
    name: []const u8,
    depth: usize,
    is_dir: bool,
    expanded: bool,
    /// Folders on this row: more than one when each of them holds only one folder (Kore's chain, VS Code's
    /// compact folders). `path` and `name` are the last; the upper ones are `chainPath`.
    chain: u8 = 1,

    /// The folder the `k`th name stands for, root-most first (the last is `path`).
    pub fn chainPath(self: Row, k: usize) []const u8 {
        var p = self.path;
        var up: usize = self.chain - 1 - @min(k, self.chain - 1);
        while (up > 0) : (up -= 1) p = std.fs.path.dirname(p) orelse p;
        return p;
    }

    /// The row is `path`, or a chain with `path` as one of its folders.
    pub fn shows(self: Row, path: []const u8) bool {
        var k: usize = 0;
        while (k < self.chain) : (k += 1) if (std.mem.eql(u8, self.chainPath(k), path)) return true;
        return false;
    }
};

/// Kore `ExplorerView.activeGuide`: the selected row's parent folder (the row itself when it is an open folder),
/// whose indent guide is drawn brighter. `null` when nothing is selected or the parent is the root.
pub const ActiveGuide = struct { path: []const u8, depth: usize };

pub fn activeGuide(rows: []const Row, selected: ?[]const u8, root: []const u8) ?ActiveGuide {
    const sel = selected orelse return null;
    var row: ?Row = null;
    for (rows) |r| if (r.shows(sel)) {
        row = r;
        break;
    };
    const r = row orelse return null;
    const parent = if (r.is_dir and r.expanded) r.path else (std.fs.path.dirname(sel) orelse return null);
    if (std.mem.eql(u8, parent, root)) return null;
    for (rows) |f| if (std.mem.eql(u8, f.path, parent)) return .{ .path = parent, .depth = f.depth };
    return null;
}

/// Whether a row at `path` lies inside the active guide's folder (Kore `row.id.hasPrefix(path + "/")`).
pub fn inGuide(g: ActiveGuide, path: []const u8) bool {
    return path.len > g.path.len and std.mem.startsWith(u8, path, g.path) and path[g.path.len] == '/';
}

/// `a2` before `a10`, case ignored: Finder's order (Kore `localizedStandardCompare`).
pub fn naturalLess(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (i < a.len and j < b.len) {
        if (std.ascii.isDigit(a[i]) and std.ascii.isDigit(b[j])) {
            var ie = i;
            while (ie < a.len and std.ascii.isDigit(a[ie])) ie += 1;
            var je = j;
            while (je < b.len and std.ascii.isDigit(b[je])) je += 1;
            const da = std.mem.trimStart(u8, a[i..ie], "0");
            const db = std.mem.trimStart(u8, b[j..je], "0");
            if (da.len != db.len) return da.len < db.len;
            const o = std.mem.order(u8, da, db);
            if (o != .eq) return o == .lt;
            i = ie;
            j = je;
            continue;
        }
        const ca = std.ascii.toLower(a[i]);
        const cb = std.ascii.toLower(b[j]);
        if (ca != cb) return ca < cb;
        i += 1;
        j += 1;
    }
    if (a.len - i != b.len - j) return a.len - i < b.len - j;
    return std.mem.order(u8, a, b) == .lt;
}

fn entryLess(_: void, a: Entry, b: Entry) bool {
    if (a.is_dir != b.is_dir) return a.is_dir;
    return naturalLess(a.name, b.name);
}

/// A name that may be given to a new file or folder: not empty, no slash, not `.` or `..`, at most 255 bytes.
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 255) return false;
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    return std.mem.indexOfAny(u8, name, "/\x00") == null;
}

pub const Tree = struct {
    gpa: std.mem.Allocator,
    root: []u8,
    /// Open folders by absolute path (keys owned).
    open: std.StringHashMapUnmanaged(void) = .empty,
    /// Folder listings by absolute path (keys and entries owned). A folder missing here is read on demand.
    cache: std.StringHashMapUnmanaged([]Entry) = .empty,
    /// Set when the root could not be read.
    unreadable: bool = false,
    /// The paths of the rows made by the last `rows` call.
    row_arena: std.heap.ArenaAllocator,

    pub fn init(gpa: std.mem.Allocator, root: []const u8) !Tree {
        var t = Tree{ .gpa = gpa, .root = try gpa.dupe(u8, std.mem.trimEnd(u8, root, "/")), .row_arena = std.heap.ArenaAllocator.init(gpa) };
        if (t.root.len == 0) {
            gpa.free(t.root);
            t.root = try gpa.dupe(u8, "/");
        }
        try t.markOpen(t.root);
        return t;
    }

    pub fn deinit(self: *Tree) void {
        self.dropCache();
        self.cache.deinit(self.gpa);
        var k = self.open.keyIterator();
        while (k.next()) |p| self.gpa.free(p.*);
        self.open.deinit(self.gpa);
        self.row_arena.deinit();
        self.gpa.free(self.root);
    }

    fn dropCache(self: *Tree) void {
        var it = self.cache.iterator();
        while (it.next()) |e| {
            for (e.value_ptr.*) |x| self.gpa.free(x.name);
            self.gpa.free(e.value_ptr.*);
            self.gpa.free(e.key_ptr.*);
        }
        self.cache.clearRetainingCapacity();
    }

    fn markOpen(self: *Tree, path: []const u8) !void {
        if (self.open.contains(path)) return;
        const k = try self.gpa.dupe(u8, path);
        errdefer self.gpa.free(k);
        try self.open.put(self.gpa, k, {});
    }

    pub fn isOpen(self: *const Tree, path: []const u8) bool {
        return self.open.contains(path);
    }

    /// The listing of a folder, read on first use. Empty when it cannot be read.
    pub fn list(self: *Tree, dir: []const u8) []const Entry {
        if (self.cache.get(dir)) |l| return l;
        return self.read(dir) catch &.{};
    }

    fn read(self: *Tree, dir: []const u8) ![]const Entry {
        const dz = try self.gpa.dupeSentinel(u8, dir, 0);
        defer self.gpa.free(dz);
        var names = fsutil.listDir(self.gpa, dz);
        defer fsutil.freeNames(self.gpa, &names);
        if (names.items.len == 0 and !fsutil.exists(dz)) {
            if (std.mem.eql(u8, dir, self.root)) self.unreadable = true;
            return &.{};
        }
        var out: std.ArrayList(Entry) = .empty;
        errdefer {
            for (out.items) |e| self.gpa.free(e.name);
            out.deinit(self.gpa);
        }
        for (names.items) |name| {
            if (isHidden(name)) continue;
            var pb: [std.fs.max_path_bytes]u8 = undefined;
            const full = std.fmt.bufPrintSentinel(&pb, "{s}/{s}", .{ if (std.mem.eql(u8, dir, "/")) "" else dir, name }, 0) catch continue;
            const st = fsutil.stat(full);
            const copy = try self.gpa.dupe(u8, name);
            errdefer self.gpa.free(copy);
            try out.append(self.gpa, .{ .name = copy, .is_dir = if (st) |s| s.is_dir else false });
        }
        std.mem.sort(Entry, out.items, {}, entryLess);
        const owned = try out.toOwnedSlice(self.gpa);
        errdefer self.gpa.free(owned);
        const key = try self.gpa.dupe(u8, dir);
        errdefer self.gpa.free(key);
        try self.cache.put(self.gpa, key, owned);
        return owned;
    }

    /// Opens or closes a folder.
    pub fn toggle(self: *Tree, path: []const u8) !void {
        if (self.open.fetchRemove(path)) |kv| {
            self.gpa.free(kv.key);
            return;
        }
        try self.expand(path);
    }

    /// Opens a folder, and the folder inside it when that is its only entry, as far down as that goes (Kore
    /// `FilesStore.load`), so a chain shows open.
    pub fn expand(self: *Tree, path: []const u8) !void {
        try self.markOpen(path);
        var cur = try self.gpa.dupe(u8, path);
        defer self.gpa.free(cur);
        var depth: usize = 0;
        while (depth < 64) : (depth += 1) {
            const entries = self.list(cur);
            if (entries.len != 1 or !entries[0].is_dir) break;
            const next = try std.fmt.allocPrint(self.gpa, "{s}{s}{s}", .{ cur, if (std.mem.eql(u8, cur, "/")) "" else "/", entries[0].name });
            self.gpa.free(cur);
            cur = next;
            try self.markOpen(cur);
        }
    }

    /// Opens every folder from the root down to the parent of `path`, so the row shows.
    pub fn reveal(self: *Tree, path: []const u8) !void {
        if (!std.mem.startsWith(u8, path, self.root)) return;
        var cur = std.fs.path.dirname(path);
        while (cur) |d| {
            if (d.len < self.root.len) break;
            try self.markOpen(d);
            if (std.mem.eql(u8, d, self.root)) break;
            cur = std.fs.path.dirname(d);
        }
    }

    /// Closes every folder but the root.
    pub fn collapseAll(self: *Tree) void {
        var drop: std.ArrayList([]const u8) = .empty;
        defer drop.deinit(self.gpa);
        var it = self.open.keyIterator();
        while (it.next()) |k| if (!std.mem.eql(u8, k.*, self.root)) drop.append(self.gpa, k.*) catch {};
        for (drop.items) |p| if (self.open.fetchRemove(p)) |kv| self.gpa.free(kv.key);
    }

    /// True when only the root is open (the header's button then offers Expand All, which this model does not need).
    pub fn allCollapsed(self: *const Tree) bool {
        return self.open.count() <= 1;
    }

    /// Reads every open folder again; the open set stays. Folders that no longer exist close.
    pub fn refresh(self: *Tree) void {
        self.dropCache();
        self.unreadable = false;
        var gone: std.ArrayList([]const u8) = .empty;
        defer gone.deinit(self.gpa);
        var it = self.open.keyIterator();
        while (it.next()) |k| {
            const z = self.gpa.dupeSentinel(u8, k.*, 0) catch continue;
            defer self.gpa.free(z);
            if (!fsutil.exists(z) and !std.mem.eql(u8, k.*, self.root)) gone.append(self.gpa, k.*) catch {};
        }
        for (gone.items) |p| if (self.open.fetchRemove(p)) |kv| self.gpa.free(kv.key);
    }

    /// A moved folder keeps its open folders, at their new paths (Kore `follow`).
    pub fn follow(self: *Tree, old: []const u8, new: []const u8) void {
        var moved: std.ArrayList([]u8) = .empty;
        defer moved.deinit(self.gpa);
        var it = self.open.keyIterator();
        while (it.next()) |k| {
            const p = k.*;
            if (std.mem.eql(u8, p, old) or (p.len > old.len and std.mem.startsWith(u8, p, old) and p[old.len] == '/')) {
                const renamed = std.fmt.allocPrint(self.gpa, "{s}{s}", .{ new, p[old.len..] }) catch continue;
                moved.append(self.gpa, renamed) catch self.gpa.free(renamed);
            }
        }
        for (moved.items) |np| {
            const old_key = std.fmt.allocPrint(self.gpa, "{s}{s}", .{ old, np[new.len..] }) catch {
                self.gpa.free(np);
                continue;
            };
            defer self.gpa.free(old_key);
            if (self.open.fetchRemove(old_key)) |kv| self.gpa.free(kv.key);
            self.open.put(self.gpa, np, {}) catch self.gpa.free(np);
        }
    }

    /// Whether `dir` is a folder this tree has listed (a change in it matters to the rows).
    pub fn listed(self: *const Tree, dir: []const u8) bool {
        return self.cache.contains(dir);
    }

    /// The visible rows in order. Their paths stay valid until the next `rows` call.
    pub fn rows(self: *Tree, out: *std.ArrayList(Row)) !void {
        out.clearRetainingCapacity();
        _ = self.row_arena.reset(.retain_capacity);
        try self.walk(self.root, 0, out);
    }

    fn walk(self: *Tree, dir: []const u8, depth: usize, out: *std.ArrayList(Row)) !void {
        const entries = self.list(dir);
        for (entries) |e| {
            var path = try self.joined(dir, e.name);
            var name = e.name;
            var chain: u8 = 1;
            // An open folder whose only entry is a folder shares its row with it.
            while (e.is_dir and chain < 32 and self.open.contains(path)) {
                const inner = self.list(path);
                if (inner.len != 1 or !inner[0].is_dir) break;
                path = try self.joined(path, inner[0].name);
                name = inner[0].name;
                chain += 1;
            }
            const expanded = e.is_dir and self.open.contains(path);
            try out.append(self.gpa, .{ .path = path, .name = name, .depth = depth, .is_dir = e.is_dir, .expanded = expanded, .chain = chain });
            if (expanded) try self.walk(path, depth + 1, out);
        }
    }

    /// `dir/name` in the row arena.
    fn joined(self: *Tree, dir: []const u8, name: []const u8) ![]const u8 {
        const n = if (std.mem.eql(u8, dir, "/")) 1 + name.len else dir.len + 1 + name.len;
        const buf = try self.row_arena.allocator().alloc(u8, n);
        if (std.mem.eql(u8, dir, "/")) {
            buf[0] = '/';
            @memcpy(buf[1..], name);
        } else {
            @memcpy(buf[0..dir.len], dir);
            buf[dir.len] = '/';
            @memcpy(buf[dir.len + 1 ..], name);
        }
        return buf;
    }

    /// `path` relative to the root, or the path itself when it is outside.
    pub fn relative(self: *const Tree, path: []const u8) []const u8 {
        if (std.mem.startsWith(u8, path, self.root) and path.len > self.root.len and path[self.root.len] == '/') return path[self.root.len + 1 ..];
        return path;
    }
};

/// Type to find (Kore `ExplorerSidebar.find`): the next row whose name starts with `query`, case ignored. A fresh
/// start, or one letter, looks from the row after the selection; a longer word keeps the selected row if it fits.
pub fn typeFindIndex(rows: []const Row, selected: ?usize, query: []const u8, fresh: bool) ?usize {
    if (rows.len == 0 or query.len == 0) return null;
    const start: usize = if (fresh or query.len == 1) (if (selected) |i| i + 1 else 0) else (selected orelse 0);
    var k: usize = 0;
    while (k < rows.len) : (k += 1) {
        const i = (start + k) % rows.len;
        if (rows[i].name.len >= query.len and std.ascii.eqlIgnoreCase(rows[i].name[0..query.len], query)) return i;
    }
    return null;
}

// Changes on disk. Each returns false on failure; the caller says why (the name exists, no permission).

/// Makes an empty file. Fails when the name is taken.
pub fn createFile(path: [:0]const u8) bool {
    if (fsutil.exists(path)) return false;
    const f = std.c.fopen(path, "w") orelse return false;
    _ = std.c.fclose(f);
    return true;
}

pub fn createFolder(path: [:0]const u8) bool {
    return std.c.mkdir(path, 0o755) == 0;
}

/// Renames within the same disk. Fails when `to` exists, so a rename never overwrites.
pub fn rename(from: [:0]const u8, to: [:0]const u8) bool {
    if (fsutil.exists(to)) return false;
    return std.c.rename(from, to) == 0;
}

// Tests

fn tmpDir(buf: []u8, tag: []const u8) ![:0]const u8 {
    const d = try std.fmt.bufPrintSentinel(buf, "/tmp/mt-tree-{s}-{d}", .{ tag, std.c.getpid() }, 0);
    _ = std.c.mkdir(d, 0o755);
    return d;
}

fn touch(dir: []const u8, name: []const u8) void {
    var b: [200]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = createFile(p);
}

fn mk(dir: []const u8, name: []const u8) void {
    var b: [200]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = createFolder(p);
}

fn rmFile(dir: []const u8, name: []const u8) void {
    var b: [200]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = std.c.unlink(p);
}

fn rmDir(dir: []const u8, name: []const u8) void {
    var b: [200]u8 = undefined;
    const p = std.fmt.bufPrintSentinel(&b, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = std.c.rmdir(p);
}

test "natural order puts 2 before 10 and ignores case" {
    try std.testing.expect(naturalLess("a2", "a10"));
    try std.testing.expect(!naturalLess("a10", "a2"));
    try std.testing.expect(naturalLess("apple", "Banana"));
    try std.testing.expect(naturalLess("x", "xy"));
    try std.testing.expect(!naturalLess("same", "same"));
}

test "valid names" {
    try std.testing.expect(validName("main.zig"));
    try std.testing.expect(validName(".gitignore"));
    try std.testing.expect(!validName(""));
    try std.testing.expect(!validName(".."));
    try std.testing.expect(!validName("a/b"));
}

test "rows list folders first, hide .git and follow the open set" {
    const gpa = std.testing.allocator;
    var b: [100]u8 = undefined;
    const root = try tmpDir(&b, "rows");
    mk(root, "src");
    mk(root, ".git");
    touch(root, "zz.txt");
    touch(root, "a10.txt");
    touch(root, "a2.txt");
    touch(root, ".DS_Store");
    var sub: [120]u8 = undefined;
    const src = try std.fmt.bufPrint(&sub, "{s}/src", .{root});
    touch(src, "main.zig");
    defer {
        rmFile(src, "main.zig");
        rmDir(root, "src");
        rmDir(root, ".git");
        rmFile(root, "zz.txt");
        rmFile(root, "a10.txt");
        rmFile(root, "a2.txt");
        rmFile(root, ".DS_Store");
        _ = std.c.rmdir(root);
    }
    var t = try Tree.init(gpa, root);
    defer t.deinit();
    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(gpa);
    try t.rows(&rows);
    try std.testing.expectEqual(@as(usize, 4), rows.items.len);
    try std.testing.expectEqualStrings("src", rows.items[0].name);
    try std.testing.expect(rows.items[0].is_dir and !rows.items[0].expanded);
    try std.testing.expectEqualStrings("a2.txt", rows.items[1].name);
    try std.testing.expectEqualStrings("a10.txt", rows.items[2].name);
    try t.toggle(rows.items[0].path);
    try t.rows(&rows);
    try std.testing.expectEqual(@as(usize, 5), rows.items.len);
    try std.testing.expectEqualStrings("main.zig", rows.items[1].name);
    try std.testing.expectEqual(@as(usize, 1), rows.items[1].depth);
    try std.testing.expectEqualStrings("src/main.zig", t.relative(rows.items[1].path));
    // collapse closes it again
    t.collapseAll();
    try t.rows(&rows);
    try std.testing.expectEqual(@as(usize, 4), rows.items.len);
    try std.testing.expect(t.allCollapsed());
}

test "reveal opens the parents of a deep path" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, "/tmp/mt-reveal-root/");
    defer t.deinit();
    try t.reveal("/tmp/mt-reveal-root/a/b/c.txt");
    try std.testing.expect(t.isOpen("/tmp/mt-reveal-root/a"));
    try std.testing.expect(t.isOpen("/tmp/mt-reveal-root/a/b"));
    try std.testing.expect(!t.isOpen("/tmp/mt-reveal-root/a/b/c.txt"));
    try std.testing.expectEqualStrings("a/b/c.txt", t.relative("/tmp/mt-reveal-root/a/b/c.txt"));
    // outside the root nothing opens
    try t.reveal("/etc/hosts");
    try std.testing.expect(!t.isOpen("/etc"));
}

test "create, rename and the rule that a rename never overwrites" {
    var b: [100]u8 = undefined;
    const root = try tmpDir(&b, "ops");
    var p1: [140]u8 = undefined;
    var p2: [140]u8 = undefined;
    const a = try std.fmt.bufPrintSentinel(&p1, "{s}/a.txt", .{root}, 0);
    const c = try std.fmt.bufPrintSentinel(&p2, "{s}/c.txt", .{root}, 0);
    defer {
        _ = std.c.unlink(a);
        _ = std.c.unlink(c);
        _ = std.c.rmdir(root);
    }
    try std.testing.expect(createFile(a));
    try std.testing.expect(!createFile(a)); // taken
    try std.testing.expect(createFile(c));
    try std.testing.expect(!rename(a, c)); // would overwrite
    _ = std.c.unlink(c);
    try std.testing.expect(rename(a, c));
    try std.testing.expect(!fsutil.exists(a));
}

test "type to find steps through names that start with the letters" {
    const rows = [_]Row{
        .{ .path = "/r/alpha", .name = "alpha", .depth = 0, .is_dir = false, .expanded = false },
        .{ .path = "/r/Apple", .name = "Apple", .depth = 0, .is_dir = false, .expanded = false },
        .{ .path = "/r/beta", .name = "beta", .depth = 0, .is_dir = false, .expanded = false },
        .{ .path = "/r/avocado", .name = "avocado", .depth = 0, .is_dir = false, .expanded = false },
    };
    try std.testing.expectEqual(@as(?usize, 0), typeFindIndex(&rows, null, "a", true));
    // The same letter again goes to the next one that starts with it.
    try std.testing.expectEqual(@as(?usize, 1), typeFindIndex(&rows, 0, "a", true));
    try std.testing.expectEqual(@as(?usize, 3), typeFindIndex(&rows, 1, "a", true));
    try std.testing.expectEqual(@as(?usize, 0), typeFindIndex(&rows, 3, "a", true)); // wraps
    // A longer word stays on the selected row when it still fits, else moves on.
    try std.testing.expectEqual(@as(?usize, 1), typeFindIndex(&rows, 1, "ap", false));
    try std.testing.expectEqual(@as(?usize, 3), typeFindIndex(&rows, 1, "av", false));
    try std.testing.expectEqual(@as(?usize, null), typeFindIndex(&rows, 1, "zz", false));
    try std.testing.expectEqual(@as(?usize, 2), typeFindIndex(&rows, 0, "B", true));
}

test "follow moves the open folders of a moved folder" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, "/r");
    defer t.deinit();
    try t.expand("/r/a");
    try t.expand("/r/a/b");
    try t.expand("/r/ab");
    t.follow("/r/a", "/r/z");
    try std.testing.expect(t.isOpen("/r/z") and t.isOpen("/r/z/b"));
    try std.testing.expect(!t.isOpen("/r/a") and !t.isOpen("/r/a/b"));
    try std.testing.expect(t.isOpen("/r/ab")); // a sibling that shares the prefix stays
}

test "a chain of single-folder folders is one row and opens together" {
    const gpa = std.testing.allocator;
    var db: [100]u8 = undefined;
    const root = try std.fmt.bufPrintSentinel(&db, "/tmp/mt-chain-{d}", .{std.c.getpid()}, 0);
    var pa: [120]u8 = undefined;
    var pb: [140]u8 = undefined;
    var pc: [160]u8 = undefined;
    const a = try std.fmt.bufPrintSentinel(&pa, "{s}/a", .{root}, 0);
    const b = try std.fmt.bufPrintSentinel(&pb, "{s}/a/b", .{root}, 0);
    const c = try std.fmt.bufPrintSentinel(&pc, "{s}/a/b/c", .{root}, 0);
    _ = std.c.mkdir(root, 0o755);
    _ = std.c.mkdir(a, 0o755);
    _ = std.c.mkdir(b, 0o755);
    _ = std.c.mkdir(c, 0o755);
    var fp: [180]u8 = undefined;
    const f = try std.fmt.bufPrintSentinel(&fp, "{s}/leaf.txt", .{c}, 0);
    try std.testing.expect(createFile(f));
    defer {
        _ = std.c.unlink(f);
        _ = std.c.rmdir(c);
        _ = std.c.rmdir(b);
        _ = std.c.rmdir(a);
        _ = std.c.rmdir(root);
    }
    var t = try Tree.init(gpa, root);
    defer t.deinit();
    var rows: std.ArrayList(Row) = .empty;
    defer rows.deinit(gpa);
    try t.rows(&rows);
    try std.testing.expectEqual(@as(usize, 1), rows.items.len);
    try std.testing.expectEqual(@as(u8, 1), rows.items[0].chain); // closed: one name
    try t.toggle(a);
    try t.rows(&rows);
    try std.testing.expectEqual(@as(usize, 2), rows.items.len); // a / b / c, then leaf.txt
    try std.testing.expectEqual(@as(u8, 3), rows.items[0].chain);
    try std.testing.expectEqualStrings("c", rows.items[0].name);
    try std.testing.expectEqualStrings(c, rows.items[0].path);
    try std.testing.expectEqualStrings(a, rows.items[0].chainPath(0));
    try std.testing.expectEqualStrings(b, rows.items[0].chainPath(1));
    try std.testing.expect(rows.items[0].shows(b) and !rows.items[0].shows(root));
    // closing the last folder keeps the chain on one row
    try t.toggle(c);
    try t.rows(&rows);
    try std.testing.expectEqual(@as(usize, 1), rows.items.len);
    try std.testing.expectEqual(@as(u8, 3), rows.items[0].chain);
    try std.testing.expect(!rows.items[0].expanded);
}

test "the active guide is the selected row's parent folder, unless that is the root" {
    const rows = [_]Row{
        .{ .path = "/r/a", .name = "a", .depth = 0, .is_dir = true, .expanded = true },
        .{ .path = "/r/a/x.txt", .name = "x.txt", .depth = 1, .is_dir = false, .expanded = false },
        .{ .path = "/r/top.txt", .name = "top.txt", .depth = 0, .is_dir = false, .expanded = false },
    };
    const g = activeGuide(&rows, "/r/a/x.txt", "/r").?;
    try std.testing.expectEqual(@as(usize, 0), g.depth);
    try std.testing.expect(inGuide(g, "/r/a/x.txt") and !inGuide(g, "/r/ab") and !inGuide(g, "/r/top.txt"));
    try std.testing.expectEqual(@as(usize, 0), activeGuide(&rows, "/r/a", "/r").?.depth); // open folder: itself
    try std.testing.expect(activeGuide(&rows, "/r/top.txt", "/r") == null);
    try std.testing.expect(activeGuide(&rows, null, "/r") == null);
}
