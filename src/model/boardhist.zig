//! Layout undo of a board (Kore `BoardHistory`): each layout step pushes the shape it replaced, ⌘Z goes
//! back one, ⇧⌘Z forward again. A shape is the tree without its content: splits with their ratios,
//! sections with name and colour, tiles by id. Tiles keep their terminals and files; undo moves them.
//!
//! A step that closed a tile gives it back on undo (Kore gives the chat back to its strip): the shape keeps
//! the tile's kind, folder and file, and undo makes a fresh terminal (its shell starts again) or file view
//! there. Redo takes such a tile out again.
const std = @import("std");
const look = @import("../ui/look.zig");
const panes = @import("panes.zig");

const Item = union(enum) {
    leaf: struct { id: panes.Id, slot: bool, kind: panes.Kind = .slot, cwd: ?[]u8 = null, path: ?[]u8 = null },
    split: struct { dir: panes.Dir, ratio: f32, pin: panes.Pin = .none },
    section: struct { id: panes.Id, name: []u8, swatch: u8 },
};

fn freeItem(gpa: std.mem.Allocator, it: Item) void {
    switch (it) {
        .section => |s| gpa.free(s.name),
        .leaf => |l| {
            if (l.cwd) |x| gpa.free(x);
            if (l.path) |x| gpa.free(x);
        },
        .split => {},
    }
}

fn freeItems(gpa: std.mem.Allocator, items: []const Item) void {
    for (items) |it| freeItem(gpa, it);
}

pub const Shape = struct {
    items: []Item,

    fn free(self: Shape, gpa: std.mem.Allocator) void {
        freeItems(gpa, self.items);
        gpa.free(self.items);
    }

    /// Same shape, same ratios (to a tenth of a point of a thousand), same names: nothing changed.
    pub fn eql(a: Shape, b: Shape) bool {
        if (a.items.len != b.items.len) return false;
        for (a.items, b.items) |x, y| {
            if (std.meta.activeTag(x) != std.meta.activeTag(y)) return false;
            switch (x) {
                .leaf => |l| if (l.id != y.leaf.id) return false,
                .split => |s| if (s.dir != y.split.dir or s.pin != y.split.pin or @abs(s.ratio - y.split.ratio) > 0.0005) return false,
                .section => |s| if (s.id != y.section.id or s.swatch != y.section.swatch or !std.mem.eql(u8, s.name, y.section.name)) return false,
            }
        }
        return true;
    }
};

pub fn capture(gpa: std.mem.Allocator, t: *const panes.Tree) !Shape {
    var list: std.ArrayList(Item) = .empty;
    errdefer {
        freeItems(gpa, list.items);
        list.deinit(gpa);
    }
    try walk(gpa, t.root, &list);
    return .{ .items = try list.toOwnedSlice(gpa) };
}

fn walk(gpa: std.mem.Allocator, n: *const panes.Node, list: *std.ArrayList(Item)) !void {
    switch (n.*) {
        .leaf => |p| {
            const cwd: ?[]u8 = if (p.cwd) |x| try gpa.dupe(u8, x) else null;
            errdefer if (cwd) |x| gpa.free(x);
            const path: ?[]u8 = if (p.path) |x| try gpa.dupe(u8, x) else null;
            errdefer if (path) |x| gpa.free(x);
            try list.append(gpa, .{ .leaf = .{ .id = p.id, .slot = p.kind == .slot, .kind = p.kind, .cwd = cwd, .path = path } });
        },
        .split => |s| {
            try list.append(gpa, .{ .split = .{ .dir = s.dir, .ratio = s.ratio, .pin = s.pin } });
            try walk(gpa, s.a, list);
            try walk(gpa, s.b, list);
        },
        .section => |s| {
            const name = try gpa.dupe(u8, s.name);
            errdefer gpa.free(name);
            try list.append(gpa, .{ .section = .{ .id = s.id, .name = name, .swatch = s.swatch } });
            try walk(gpa, s.child, list);
        },
    }
}

pub const Hist = struct {
    gpa: std.mem.Allocator,
    undo: std.ArrayList(Shape) = .empty,
    redo: std.ArrayList(Shape) = .empty,
    /// Tiles an undo made again: a redo may take them out.
    revived: std.ArrayList(panes.Id) = .empty,

    pub fn create(gpa: std.mem.Allocator) !*Hist {
        const h = try gpa.create(Hist);
        h.* = .{ .gpa = gpa };
        return h;
    }

    pub fn destroy(self: *Hist) void {
        self.clear();
        self.undo.deinit(self.gpa);
        self.redo.deinit(self.gpa);
        self.revived.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    fn clear(self: *Hist) void {
        for (self.undo.items) |s| s.free(self.gpa);
        for (self.redo.items) |s| s.free(self.gpa);
        self.undo.clearRetainingCapacity();
        self.redo.clearRetainingCapacity();
        self.revived.clearRetainingCapacity();
    }

    fn wasRevived(self: *const Hist, id: panes.Id) bool {
        return std.mem.indexOfScalar(panes.Id, self.revived.items, id) != null;
    }

    pub fn canUndo(self: *const Hist) bool {
        return self.undo.items.len > 0;
    }
    pub fn canRedo(self: *const Hist) bool {
        return self.redo.items.len > 0;
    }
};

/// Call before a layout step. The step is kept only when `settle` finds the layout changed.
pub fn push(t: *panes.Tree) void {
    const gpa = t.gpa;
    const h = t.hist orelse blk: {
        const made = Hist.create(gpa) catch return;
        t.hist = made;
        break :blk made;
    };
    const shape = capture(gpa, t) catch return;
    h.undo.append(gpa, shape) catch return shape.free(gpa);
    if (h.undo.items.len > look.board.undo_depth) {
        h.undo.items[0].free(gpa);
        _ = h.undo.orderedRemove(0);
    }
    for (h.redo.items) |s| s.free(gpa);
    h.redo.clearRetainingCapacity();
}

/// After a layout step: a step that changed nothing leaves no entry.
pub fn settle(t: *panes.Tree) void {
    const h = t.hist orelse return;
    if (h.undo.items.len == 0) return;
    const now = capture(t.gpa, t) catch return;
    defer now.free(t.gpa);
    if (h.undo.getLast().eql(now)) {
        h.undo.pop().?.free(t.gpa);
    }
}

pub const Step = enum { undone, nothing, lost };

/// Goes back (`forward` false) or forward one step. `lost` when the step needed a tile that is gone: the
/// history is cleared and the layout stays.
pub fn go(t: *panes.Tree, forward: bool) !Step {
    const h = t.hist orelse return .nothing;
    const from = if (forward) &h.redo else &h.undo;
    const to = if (forward) &h.undo else &h.redo;
    if (from.items.len == 0) return .nothing;
    const here = try capture(t.gpa, t);
    errdefer here.free(t.gpa);
    try to.ensureUnusedCapacity(t.gpa, 1);
    const shape = from.items[from.items.len - 1];
    if (!(try restore(t, shape))) {
        here.free(t.gpa);
        h.clear();
        return .lost;
    }
    _ = from.pop();
    shape.free(t.gpa);
    to.appendAssumeCapacity(here);
    return .undone;
}

/// Rebuilds the tree in `shape`, moving the panes of the current tree into it. False, and the tree untouched,
/// when the shape names a tile that no longer exists and was not a slot, or the tree holds a tile
/// with content that the shape does not name.
fn restore(t: *panes.Tree, shape: Shape) !bool {
    const gpa = t.gpa;
    var ids: std.ArrayList(panes.Id) = .empty;
    defer ids.deinit(gpa);
    try t.leaves(&ids);
    for (ids.items) |id| {
        var named = false;
        for (shape.items) |it| if (it == .leaf and it.leaf.id == id) {
            named = true;
        };
        if (!named and t.find(id).?.kind != .slot and !(if (t.hist) |h| h.wasRevived(id) else false)) return false;
    }
    if (t.hist) |h| {
        try h.revived.ensureUnusedCapacity(gpa, shape.items.len);
        for (shape.items) |it| if (it == .leaf and needsRevive(t, it.leaf)) h.revived.appendAssumeCapacity(it.leaf.id);
    } else for (shape.items) |it| if (it == .leaf and needsRevive(t, it.leaf)) return false;
    var at: usize = 0;
    const root = try build(t, shape, &at);
    // The old nodes are freed; the panes that moved into the new ones are not theirs any more.
    const old = t.root;
    for (ids.items) |id| {
        var named = false;
        for (shape.items) |it| if (it == .leaf and it.leaf.id == id) {
            named = true;
        };
        var carried = false;
        for (shape.items) |it| if (it == .leaf and it.leaf.id == id and carries(t, it.leaf)) {
            carried = true;
        };
        if (named and carried) {
            const p = findIn(old, id).?;
            p.cwd = null;
            p.title = null;
            p.path = null;
        }
    }
    panes.Tree.freeNode(gpa, old);
    t.root = root;
    return true;
}

fn findIn(n: *panes.Node, id: panes.Id) ?*panes.Pane {
    switch (n.*) {
        .leaf => |*p| return if (p.id == id) p else null,
        .split => |s| return findIn(s.a, id) orelse findIn(s.b, id),
        .section => |s| return findIn(s.child, id),
    }
}

/// The tile keeps its own pane in the rebuilt tree: not a closed one made again, not a revived one closed again.
fn carries(t: *const panes.Tree, l: anytype) bool {
    if (needsRevive(t, l)) return false;
    const p = t.find(l.id) orelse return false;
    if (l.slot and p.kind != .slot) return if (t.hist) |h| !h.wasRevived(l.id) else true;
    return true;
}

/// The shape names a terminal or file that is gone, or that closing left as a slot.
fn needsRevive(t: *const panes.Tree, l: anytype) bool {
    if (l.slot or l.kind == .slot) return false;
    const p = t.find(l.id) orelse return true;
    return p.kind == .slot;
}

/// A tile the shape names and the tree no longer has: a slot, or the closed terminal or file made again.
fn revive(gpa: std.mem.Allocator, l: anytype) !panes.Pane {
    if (l.slot) return .{ .id = l.id, .kind = .slot };
    const cwd: ?[]u8 = if (l.cwd) |x| try gpa.dupe(u8, x) else null;
    errdefer if (cwd) |x| gpa.free(x);
    const path: ?[]u8 = if (l.path) |x| try gpa.dupe(u8, x) else null;
    return .{ .id = l.id, .kind = l.kind, .cwd = cwd, .path = path };
}

fn build(t: *panes.Tree, shape: Shape, at: *usize) !*panes.Node {
    const gpa = t.gpa;
    const it = shape.items[at.*];
    at.* += 1;
    const n = try gpa.create(panes.Node);
    errdefer gpa.destroy(n);
    switch (it) {
        .leaf => |l| {
            n.* = .{ .leaf = if (findIn(t.root, l.id)) |p| (if (!carries(t, l)) try revive(gpa, l) else p.*) else try revive(gpa, l) };
        },
        .split => |s| {
            const a = try build(t, shape, at);
            errdefer panes.Tree.freeNode(gpa, a);
            const b = try build(t, shape, at);
            n.* = .{ .split = .{ .dir = s.dir, .ratio = s.ratio, .a = a, .b = b, .pin = s.pin } };
        },
        .section => |s| {
            const name = try gpa.dupe(u8, s.name);
            errdefer gpa.free(name);
            const child = try build(t, shape, at);
            n.* = .{ .section = .{ .id = s.id, .name = name, .swatch = s.swatch, .child = child } };
        },
    }
    return n;
}

test "undo and redo restore the ratio and a split's slot" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .slot }, false);
    push(&t);
    panes.Tree.setRatio(t.root.section.child, 0.3);
    settle(&t);
    try std.testing.expect(t.hist.?.canUndo());
    try std.testing.expectEqual(Step.undone, try go(&t, false));
    try std.testing.expectEqual(@as(f32, 0.5), t.root.section.child.split.ratio);
    try std.testing.expectEqual(Step.undone, try go(&t, true));
    try std.testing.expectEqual(@as(f32, 0.3), t.root.section.child.split.ratio);
    try std.testing.expectEqual(Step.nothing, try go(&t, true));
}

test "a step that changed nothing leaves no entry" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    push(&t);
    settle(&t);
    try std.testing.expect(!t.hist.?.canUndo());
}

test "undo of a split drops the new slot and keeps a terminal's cwd" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .terminal, .cwd = try gpa.dupe(u8, "/work") });
    defer t.deinit();
    push(&t);
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .slot }, false);
    settle(&t);
    try std.testing.expectEqual(@as(usize, 2), t.count());
    try std.testing.expectEqual(Step.undone, try go(&t, false));
    try std.testing.expectEqual(@as(usize, 1), t.count());
    try std.testing.expectEqualStrings("/work", t.find(1).?.cwd.?);
    // Redo brings the slot back.
    try std.testing.expectEqual(Step.undone, try go(&t, true));
    try std.testing.expectEqual(@as(usize, 2), t.count());
    try std.testing.expectEqual(panes.Kind.slot, t.find(2).?.kind);
    try std.testing.expectEqualStrings("/work", t.find(1).?.cwd.?);
}

test "undo gives a closed terminal back and redo takes it out again" {
    const gpa = std.testing.allocator;
    var t = try panes.Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .terminal });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .terminal, .cwd = try gpa.dupe(u8, "/work") }, false);
    push(&t);
    try std.testing.expectEqual(panes.Tree.Closed.removed, t.closeLeaf(2));
    settle(&t);
    try std.testing.expectEqual(@as(usize, 1), t.count());
    try std.testing.expectEqual(Step.undone, try go(&t, false));
    try std.testing.expectEqual(@as(usize, 2), t.count());
    try std.testing.expectEqual(panes.Kind.terminal, t.find(2).?.kind);
    try std.testing.expectEqualStrings("/work", t.find(2).?.cwd.?);
    try std.testing.expectEqual(Step.undone, try go(&t, true));
    try std.testing.expectEqual(@as(usize, 1), t.count());
}
