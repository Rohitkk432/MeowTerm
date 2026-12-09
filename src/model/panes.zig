//! A tab's pane tree. Pure Zig: leaves carry a pane id and its shell state, inner nodes are splits.
//! The UI maps pane ids to surfaces and asks `layout` for rectangles.
const std = @import("std");
const look = @import("../ui/look.zig");
const boardhist = @import("boardhist.zig");

pub const Id = u64;

/// `horizontal` puts the new pane to the right, `vertical` puts it below.
pub const Dir = enum { horizontal, vertical };

/// What a pane shows. A terminal has a Ghostty surface, a file has the editor or a viewer (R5), a slot is an
/// empty tile of a board (R6) that waits for a terminal or a file.
pub const Kind = enum { terminal, file, slot };

pub const Pane = struct {
    id: Id,
    cwd: ?[]u8 = null,
    title: ?[]u8 = null,
    kind: Kind = .terminal,
    /// Absolute path of a file pane.
    path: ?[]u8 = null,
    /// Unsaved edits in a file pane. Not saved in the session: the editor knows.
    dirty: bool = false,
    /// A file pane opened by a single click: it is replaced by the next preview.
    preview: bool = false,
};

/// A board split can pin one flat side at a chip's height: the side keeps `look.board.chip`
/// at any window size, and `ratio` is only kept for when the pin goes.
pub const Pin = enum { none, a, b };

pub const Split = struct { dir: Dir, ratio: f32 = 0.5, a: *Node, b: *Node, pin: Pin = .none };

/// A named part of a board (R6): a header with the name above a body that holds its own tree of tiles.
pub const Section = struct {
    id: Id,
    name: []u8,
    /// 0 none, 1 to 4 the shades of blue, 5 neutral.
    swatch: u8 = 0,
    child: *Node,
};

pub const Node = union(enum) { leaf: Pane, split: Split, section: Section };

pub const Rect = struct { x: f64, y: f64, w: f64, h: f64 };

pub const Side = enum { up, down, left, right };

/// Where a tile moved by its header lands.
pub const Drop = union(enum) {
    /// Beside a tile, splitting it.
    beside: struct { pane: Id, side: Side },
    /// In another tile's place; a slot takes the moved tile.
    swap: Id,
    /// Into a section, in its slot or beside its tiles.
    into: Id,
    /// A new section at the tab's edge, holding it.
    new_section: Side,
};

/// Neither side of a split gets smaller than this share.
pub const min_ratio: f64 = look.split.min_ratio;

/// One split as the UI needs it: the node to change, the area it divides and the divider line.
pub const Divider = struct { node: *Node, dir: Dir, area: Rect, line: Rect };

/// The ratio a pointer position `p` (along the split axis, in the same coordinates as `area`) means.
pub fn ratioAt(d: Divider, p: f64) f64 {
    const gap: f64 = look.split.gap;
    return switch (d.dir) {
        .horizontal => (p - d.area.x - gap / 2) / (d.area.w - gap),
        .vertical => (p - d.area.y - gap / 2) / (d.area.h - gap),
    };
}

pub const Placed = struct { pane: Id, rect: Rect };

/// A board section as laid out: its whole rectangle, header included.
pub const SectionRect = struct { id: Id, rect: Rect };

/// Section header height and the space between a section's edge and its tiles.
pub const section_header: f64 = look.board.header;
pub const section_inset: f64 = look.board.inset;

pub fn freePane(gpa: std.mem.Allocator, p: Pane) void {
    if (p.cwd) |s| gpa.free(s);
    if (p.title) |s| gpa.free(s);
    if (p.path) |s| gpa.free(s);
}

pub const Tree = struct {
    gpa: std.mem.Allocator,
    root: *Node,
    /// Layout undo of a board (`boardhist.zig`); null until the first step.
    hist: ?*boardhist.Hist = null,

    pub fn init(gpa: std.mem.Allocator, pane: Pane) !Tree {
        const n = try gpa.create(Node);
        n.* = .{ .leaf = pane };
        return .{ .gpa = gpa, .root = n };
    }

    pub fn deinit(self: *Tree) void {
        if (self.hist) |h| h.destroy();
        self.hist = null;
        freeNode(self.gpa, self.root);
    }

    pub fn freeNode(gpa: std.mem.Allocator, n: *Node) void {
        switch (n.*) {
            .leaf => |p| freePane(gpa, p),
            .split => |s| {
                freeNode(gpa, s.a);
                freeNode(gpa, s.b);
            },
            .section => |s| {
                gpa.free(s.name);
                freeNode(gpa, s.child);
            },
        }
        gpa.destroy(n);
    }

    /// A deep copy without the undo history: what a closed board keeps to come back from (Reopen Closed Tab).
    pub fn clone(self: *const Tree) !Tree {
        return .{ .gpa = self.gpa, .root = try cloneNode(self.gpa, self.root) };
    }

    fn cloneNode(gpa: std.mem.Allocator, n: *const Node) !*Node {
        const out = try gpa.create(Node);
        errdefer gpa.destroy(out);
        switch (n.*) {
            .leaf => |p| {
                var c = p;
                c.cwd = null;
                c.title = null;
                c.path = null;
                c.dirty = false;
                c.preview = false;
                errdefer freePane(gpa, c);
                if (p.cwd) |x| c.cwd = try gpa.dupe(u8, x);
                if (p.title) |x| c.title = try gpa.dupe(u8, x);
                if (p.path) |x| c.path = try gpa.dupe(u8, x);
                out.* = .{ .leaf = c };
            },
            .split => |s| {
                const a = try cloneNode(gpa, s.a);
                errdefer freeNode(gpa, a);
                const b = try cloneNode(gpa, s.b);
                out.* = .{ .split = .{ .dir = s.dir, .ratio = s.ratio, .a = a, .b = b, .pin = s.pin } };
            },
            .section => |s| {
                const name = try gpa.dupe(u8, s.name);
                errdefer gpa.free(name);
                const child = try cloneNode(gpa, s.child);
                out.* = .{ .section = .{ .id = s.id, .name = name, .swatch = s.swatch, .child = child } };
            },
        }
        return out;
    }

    pub fn find(self: *const Tree, id: Id) ?*Pane {
        return findIn(self.root, id);
    }

    fn findIn(n: *Node, id: Id) ?*Pane {
        switch (n.*) {
            .leaf => |*p| return if (p.id == id) p else null,
            .split => |s| return findIn(s.a, id) orelse findIn(s.b, id),
            .section => |s| return findIn(s.child, id),
        }
    }

    /// Splits the leaf `target`; the new pane `fresh` comes second (right or below).
    pub fn split(self: *Tree, target: Id, dir: Dir, fresh: Pane) !void {
        _ = try self.splitAt(target, dir, fresh, false);
    }

    /// As `split`; with `before` the new pane comes first (left or above).
    pub fn splitAt(self: *Tree, target: Id, dir: Dir, fresh: Pane, before: bool) !*Node {
        const leaf = findNode(self.root, target) orelse return error.NoSuchPane;
        const a = try self.gpa.create(Node);
        errdefer self.gpa.destroy(a);
        const b = try self.gpa.create(Node);
        errdefer self.gpa.destroy(b);
        a.* = if (before) .{ .leaf = fresh } else leaf.*;
        b.* = if (before) leaf.* else .{ .leaf = fresh };
        leaf.* = .{ .split = .{ .dir = dir, .a = a, .b = b } };
        return leaf;
    }

    fn findNode(n: *Node, id: Id) ?*Node {
        switch (n.*) {
            .leaf => |p| return if (p.id == id) n else null,
            .split => |s| return findNode(s.a, id) orelse findNode(s.b, id),
            .section => |s| return findNode(s.child, id),
        }
    }

    /// Removes a leaf; its sibling takes the parent's place. False when it was the only pane
    /// (the tree is then left alone and the caller closes the tab).
    pub fn remove(self: *Tree, id: Id) bool {
        return self.closeLeaf(id) == .removed;
    }

    /// What closing a tile did. `last` leaves the tree alone: the caller closes the tab.
    pub const Closed = enum { removed, slotted, last, missing };

    /// Closes a leaf. In a plain tab the sibling takes the parent's place. On a board the only tile of a
    /// section becomes a slot (the section stays); a slot that is its section's only tile takes the section
    /// away, unless it is the board's only section.
    pub fn closeLeaf(self: *Tree, id: Id) Closed {
        if (self.root.* == .leaf) return if (self.root.leaf.id == id) .last else .missing;
        return closeIn(self.gpa, self.root, id);
    }

    fn makeSlot(gpa: std.mem.Allocator, leaf: *Node) void {
        const id = leaf.leaf.id;
        freePane(gpa, leaf.leaf);
        leaf.* = .{ .leaf = .{ .id = id, .kind = .slot } };
    }

    fn closeIn(gpa: std.mem.Allocator, n: *Node, id: Id) Closed {
        switch (n.*) {
            .leaf => return .missing,
            .section => |s| {
                if (s.child.* == .leaf) {
                    if (s.child.leaf.id != id) return .missing;
                    if (s.child.leaf.kind == .slot) return .last;
                    makeSlot(gpa, s.child);
                    return .slotted;
                }
                return closeIn(gpa, s.child, id);
            },
            .split => |s| {
                inline for (.{ .{ s.a, s.b }, .{ s.b, s.a } }) |pair| {
                    const c = pair[0];
                    if (c.* == .leaf and c.leaf.id == id) {
                        const keep = pair[1].*;
                        freeNode(gpa, c);
                        gpa.destroy(pair[1]);
                        n.* = keep;
                        return .removed;
                    }
                    if (c.* == .section and c.section.child.* == .leaf and c.section.child.leaf.id == id) {
                        if (c.section.child.leaf.kind != .slot) {
                            makeSlot(gpa, c.section.child);
                            return .slotted;
                        }
                        const keep = pair[1].*;
                        freeNode(gpa, c);
                        gpa.destroy(pair[1]);
                        n.* = keep;
                        return .removed;
                    }
                }
                const ra = closeIn(gpa, s.a, id);
                if (ra != .missing) return ra;
                return closeIn(gpa, s.b, id);
            },
        }
    }

    pub fn count(self: *const Tree) usize {
        return countIn(self.root);
    }

    fn countIn(n: *const Node) usize {
        return switch (n.*) {
            .leaf => 1,
            .split => |s| countIn(s.a) + countIn(s.b),
            .section => |s| countIn(s.child),
        };
    }

    /// Leaves in reading order (left to right, top to bottom).
    pub fn leaves(self: *const Tree, out: *std.ArrayList(Id)) !void {
        try leavesIn(self.gpa, self.root, out);
    }

    fn leavesIn(gpa: std.mem.Allocator, n: *const Node, out: *std.ArrayList(Id)) !void {
        switch (n.*) {
            .leaf => |p| try out.append(gpa, p.id),
            .split => |s| {
                try leavesIn(gpa, s.a, out);
                try leavesIn(gpa, s.b, out);
            },
            .section => |s| try leavesIn(gpa, s.child, out),
        }
    }

    /// The pane after (`step` 1) or before (`step` -1) `id`, wrapping.
    pub fn neighbor(self: *const Tree, id: Id, step: i32) !Id {
        var list: std.ArrayList(Id) = .empty;
        defer list.deinit(self.gpa);
        try self.leaves(&list);
        const i = std.mem.indexOfScalar(Id, list.items, id) orelse return id;
        const n: i64 = @intCast(list.items.len);
        const j = @mod(@as(i64, @intCast(i)) + step, n);
        return list.items[@intCast(j)];
    }

    pub fn layout(self: *const Tree, area: Rect, out: *std.ArrayList(Placed)) !void {
        var ctx = Ctx{ .gpa = self.gpa, .out = out };
        try layoutIn(&ctx, self.root, area);
    }

    /// As `layout`, and one entry per split for the draggable divider.
    pub fn layoutDividers(self: *const Tree, area: Rect, out: *std.ArrayList(Placed), divs: *std.ArrayList(Divider)) !void {
        var ctx = Ctx{ .gpa = self.gpa, .out = out, .divs = divs };
        try layoutIn(&ctx, self.root, area);
    }

    /// As `layoutDividers`, and the rectangle of every board section.
    pub fn layoutBoard(self: *const Tree, area: Rect, out: *std.ArrayList(Placed), divs: *std.ArrayList(Divider), secs: *std.ArrayList(SectionRect)) !void {
        var ctx = Ctx{ .gpa = self.gpa, .out = out, .divs = divs, .secs = secs };
        try layoutIn(&ctx, self.root, area);
    }

    const Ctx = struct {
        gpa: std.mem.Allocator,
        out: *std.ArrayList(Placed),
        divs: ?*std.ArrayList(Divider) = null,
        secs: ?*std.ArrayList(SectionRect) = null,
    };

    fn layoutIn(ctx: *Ctx, n: *Node, r: Rect) !void {
        switch (n.*) {
            .leaf => |p| try ctx.out.append(ctx.gpa, .{ .pane = p.id, .rect = r }),
            .section => |s| {
                if (ctx.secs) |l| try l.append(ctx.gpa, .{ .id = s.id, .rect = r });
                const body = Rect{
                    .x = r.x + section_inset,
                    .y = r.y + section_header,
                    .w = @max(r.w - 2 * section_inset, 1),
                    .h = @max(r.h - section_header - section_inset, 1),
                };
                try layoutIn(ctx, s.child, body);
            },
            .split => |s| {
                const gap: f64 = look.split.gap;
                const ratio: f64 = s.ratio;
                switch (s.dir) {
                    .horizontal => {
                        const w1 = @floor((r.w - gap) * ratio);
                        if (ctx.divs) |d| try d.append(ctx.gpa, .{ .node = n, .dir = s.dir, .area = r, .line = .{ .x = r.x + w1, .y = r.y, .w = gap, .h = r.h } });
                        try layoutIn(ctx, s.a, .{ .x = r.x, .y = r.y, .w = w1, .h = r.h });
                        try layoutIn(ctx, s.b, .{ .x = r.x + w1 + gap, .y = r.y, .w = r.w - w1 - gap, .h = r.h });
                    },
                    .vertical => {
                        const h1 = verticalCut(s, r.h);
                        if (ctx.divs) |d| try d.append(ctx.gpa, .{ .node = n, .dir = s.dir, .area = r, .line = .{ .x = r.x, .y = r.y + h1, .w = r.w, .h = gap } });
                        try layoutIn(ctx, s.a, .{ .x = r.x, .y = r.y, .w = r.w, .h = h1 });
                        try layoutIn(ctx, s.b, .{ .x = r.x, .y = r.y + h1 + gap, .w = r.w, .h = r.h - h1 - gap });
                    },
                }
            },
        }
    }

    /// The top side's height of a vertical split in `h`: the ratio's, or with a pin the chip's (the side must still be flat).
    fn verticalCut(s: Split, h: f64) f64 {
        const chip = look.z(look.board.chip);
        return switch (s.pin) {
            .a => if (isFlat(s.a)) @min(chip, @max(h - look.split.gap, 0)) else @floor((h - look.split.gap) * s.ratio),
            .b => if (isFlat(s.b)) @max(h - look.split.gap - chip, 0) else @floor((h - look.split.gap) * s.ratio),
            .none => @floor((h - look.split.gap) * s.ratio),
        };
    }

    /// Any file pane with unsaved edits.
    pub fn anyDirty(self: *const Tree) bool {
        return dirtyIn(self.root);
    }

    fn dirtyIn(n: *const Node) bool {
        return switch (n.*) {
            .leaf => |p| p.kind == .file and p.dirty,
            .split => |s| dirtyIn(s.a) or dirtyIn(s.b),
            .section => |s| dirtyIn(s.child),
        };
    }

    // Boards (R6). A board is a tree whose leaves sit under named sections.

    /// A board with one section that holds one slot.
    pub fn initBoard(gpa: std.mem.Allocator, section_id: Id, name: []const u8, slot: Pane) !Tree {
        const leaf = try gpa.create(Node);
        errdefer gpa.destroy(leaf);
        leaf.* = .{ .leaf = slot };
        const nm = try gpa.dupe(u8, name);
        errdefer gpa.free(nm);
        const root = try gpa.create(Node);
        root.* = .{ .section = .{ .id = section_id, .name = nm, .child = leaf } };
        return .{ .gpa = gpa, .root = root };
    }

    pub fn isBoard(self: *const Tree) bool {
        return hasSection(self.root);
    }

    fn hasSection(n: *const Node) bool {
        return switch (n.*) {
            .section => true,
            .split => |s| hasSection(s.a) or hasSection(s.b),
            .leaf => false,
        };
    }

    fn findSectionNode(n: *Node, id: Id) ?*Node {
        switch (n.*) {
            .section => |s| return if (s.id == id) n else null,
            .split => |s| return findSectionNode(s.a, id) orelse findSectionNode(s.b, id),
            .leaf => return null,
        }
    }

    pub fn findSection(self: *const Tree, id: Id) ?*Section {
        const n = findSectionNode(self.root, id) orelse return null;
        return &n.section;
    }

    /// The section a pane sits in; null in a plain tab.
    pub fn sectionOf(self: *const Tree, pane_id: Id) ?*Section {
        return sectionOfIn(self.root, pane_id, null);
    }

    fn sectionOfIn(n: *Node, pane_id: Id, cur: ?*Section) ?*Section {
        switch (n.*) {
            .leaf => |p| return if (p.id == pane_id) cur else null,
            .split => |s| return sectionOfIn(s.a, pane_id, cur) orelse sectionOfIn(s.b, pane_id, cur),
            .section => |*s| return sectionOfIn(s.child, pane_id, s),
        }
    }

    /// Section ids in reading order.
    pub fn sectionIds(self: *const Tree, out: *std.ArrayList(Id)) !void {
        try sectionIdsIn(self.gpa, self.root, out);
    }

    fn sectionIdsIn(gpa: std.mem.Allocator, n: *const Node, out: *std.ArrayList(Id)) !void {
        switch (n.*) {
            .section => |s| try out.append(gpa, s.id),
            .split => |s| {
                try sectionIdsIn(gpa, s.a, out);
                try sectionIdsIn(gpa, s.b, out);
            },
            .leaf => {},
        }
    }

    /// A new section next to `target` (a section id) with one slot. `before` puts it left of or above.
    pub fn splitSection(self: *Tree, target: Id, dir: Dir, section_id: Id, name: []const u8, slot: Pane, before: bool) !void {
        const node = findSectionNode(self.root, target) orelse return error.NoSuchSection;
        const leaf = try self.gpa.create(Node);
        errdefer self.gpa.destroy(leaf);
        leaf.* = .{ .leaf = slot };
        const nm = try self.gpa.dupe(u8, name);
        errdefer self.gpa.free(nm);
        const fresh = try self.gpa.create(Node);
        errdefer self.gpa.destroy(fresh);
        const old = try self.gpa.create(Node);
        fresh.* = .{ .section = .{ .id = section_id, .name = nm, .child = leaf } };
        old.* = node.*;
        node.* = .{ .split = .{ .dir = dir, .a = if (before) fresh else old, .b = if (before) old else fresh } };
    }

    fn countLeavesIn(n: *const Node) usize {
        return switch (n.*) {
            .leaf => 1,
            .split => |s| countLeavesIn(s.a) + countLeavesIn(s.b),
            .section => |s| countLeavesIn(s.child),
        };
    }

    fn isSlot(n: *const Node) bool {
        return n.* == .leaf and n.leaf.kind == .slot;
    }

    /// the reference design `Board.mergeSection`: the tiles of `source` go under those of `target` (a column, `target` taking the
    /// share its tile count has of the two), then `source` is gone. A lone empty slot is not a tile and is dropped.
    /// False when either section is missing, they are the same, or `source` is the only section.
    pub fn mergeSection(self: *Tree, source: Id, target: Id) !bool {
        if (source == target or self.root.* == .section) return false;
        const sn = findSectionNode(self.root, source) orelse return false;
        const tn = findSectionNode(self.root, target) orelse return false;
        const moved = sn.section.child;
        const old = tn.section.child;
        if (isSlot(moved)) {
            // Nothing to bring over.
            return self.removeSection(source);
        }
        // A placeholder takes the place of the body so removing `source` frees only the placeholder.
        const dummy = try self.gpa.create(Node);
        errdefer self.gpa.destroy(dummy);
        dummy.* = .{ .leaf = .{ .id = 0 } };
        if (isSlot(old)) {
            tn.section.child = moved;
            freeNode(self.gpa, old);
        } else {
            const merged = try self.gpa.create(Node);
            const from: f32 = @floatFromInt(countLeavesIn(moved));
            const to: f32 = @floatFromInt(countLeavesIn(old));
            merged.* = .{ .split = .{ .dir = .vertical, .ratio = to / (from + to), .a = old, .b = moved } };
            tn.section.child = merged;
        }
        sn.section.child = dummy;
        return self.removeSection(source);
    }

    /// Removes a section with its tiles. False when it is the only one.
    pub fn removeSection(self: *Tree, id: Id) bool {
        if (self.root.* == .section) return false;
        return removeSectionIn(self.gpa, self.root, id);
    }

    fn removeSectionIn(gpa: std.mem.Allocator, n: *Node, id: Id) bool {
        const s = n.split;
        inline for (.{ .{ s.a, s.b }, .{ s.b, s.a } }) |pair| {
            if (pair[0].* == .section and pair[0].section.id == id) {
                const keep = pair[1].*;
                freeNode(gpa, pair[0]);
                gpa.destroy(pair[1]);
                n.* = keep;
                return true;
            }
        }
        if (s.a.* == .split and removeSectionIn(gpa, s.a, id)) return true;
        if (s.b.* == .split and removeSectionIn(gpa, s.b, id)) return true;
        return false;
    }

    /// Puts another tab's whole tree into a section: in place of its slot, or beside its tiles. The tree
    /// `other_root` is owned by this tree afterwards.
    pub fn graft(self: *Tree, section_id: Id, other_root: *Node, dir: Dir) !void {
        const node = findSectionNode(self.root, section_id) orelse return error.NoSuchSection;
        const sec = &node.section;
        if (sec.child.* == .leaf and sec.child.leaf.kind == .slot) {
            freeNode(self.gpa, sec.child);
            sec.child = other_root;
            return;
        }
        const wrap = try self.gpa.create(Node);
        wrap.* = .{ .split = .{ .dir = dir, .a = sec.child, .b = other_root } };
        sec.child = wrap;
    }

    /// The section a tile from outside the board joins first for `drop`: the one the drop names, or the first.
    pub fn sectionForDrop(self: *const Tree, drop: Drop) ?Id {
        var ids: std.ArrayList(Id) = .empty;
        defer ids.deinit(self.gpa);
        self.sectionIds(&ids) catch return null;
        if (ids.items.len == 0) return null;
        return switch (drop) {
            .into => |sid| sid,
            .beside => |b| if (self.sectionOf(b.pane)) |s| s.id else ids.items[0],
            .swap => |o| if (self.sectionOf(o)) |s| s.id else ids.items[0],
            .new_section => ids.items[0],
        };
    }

    /// A slot in the room a grip opened: inside the split `node`, at the side the pull went to
    /// (`forward`: toward b, so the slot comes first in b's part; else last in a's). `ratio` divides that part
    /// between the slot and the old side. The split's own ratio and the other side stay as they were.
    pub fn openSlot(self: *Tree, node: *Node, forward: bool, ratio: f64, slot: Pane) !void {
        if (node.* != .split) return error.NotASplit;
        const sp = &node.split;
        const leaf = try self.gpa.create(Node);
        errdefer self.gpa.destroy(leaf);
        const inner = try self.gpa.create(Node);
        leaf.* = .{ .leaf = slot };
        const r: f32 = @floatCast(std.math.clamp(ratio, 0.01, 0.99));
        if (forward) {
            inner.* = .{ .split = .{ .dir = sp.dir, .ratio = r, .a = leaf, .b = sp.b } };
            sp.b = inner;
        } else {
            inner.* = .{ .split = .{ .dir = sp.dir, .ratio = r, .a = sp.a, .b = leaf } };
            sp.a = inner;
        }
        sp.pin = .none;
    }

    /// Takes a pane out of the tree to put it elsewhere (Move to Its Own Tab). A tile that was its section's
    /// only one leaves a slot with the id `slot_id`. Null when it is the board's last tile (it stays).
    pub fn take(self: *Tree, id: Id, slot_id: Id) ?Pane {
        const p = self.find(id) orelse return null;
        const copy = p.*;
        p.cwd = null;
        p.title = null;
        p.path = null;
        switch (self.closeLeaf(id)) {
            .removed => return copy,
            .slotted => {
                if (self.find(id)) |sl| sl.id = slot_id;
                return copy;
            },
            .last, .missing => {
                if (self.find(id)) |q| {
                    q.cwd = copy.cwd;
                    q.title = copy.title;
                    q.path = copy.path;
                }
                return null;
            },
        }
    }

    /// Turns a pane into a terminal or a file in place (a slot that gets its content).
    pub fn convert(self: *Tree, id: Id, kind: Kind, cwd: ?[]const u8, path: ?[]const u8) !void {
        const p = self.find(id) orelse return error.NoSuchPane;
        const c: ?[]u8 = if (cwd) |x| try self.gpa.dupe(u8, x) else null;
        errdefer if (c) |x| self.gpa.free(x);
        const f: ?[]u8 = if (path) |x| try self.gpa.dupe(u8, x) else null;
        freePane(self.gpa, p.*);
        p.* = .{ .id = id, .kind = kind, .cwd = c, .path = f };
    }

    /// The pane in a direction from `from`, by the rectangles of a nominal 10000 by 10000 area:
    /// the nearest pane across the shared edge, ties broken by the closest centre on the other axis.
    /// Null when no pane lies that way (no wrap).
    pub fn directional(self: *const Tree, from: Id, side: Side) !?Id {
        var placed: std.ArrayList(Placed) = .empty;
        defer placed.deinit(self.gpa);
        try self.layout(.{ .x = 0, .y = 0, .w = 10000, .h = 10000 }, &placed);
        var me: ?Rect = null;
        for (placed.items) |p| {
            if (p.pane == from) me = p.rect;
        }
        const r = me orelse return null;
        var best: ?Id = null;
        var best_gap: f64 = std.math.inf(f64);
        var best_off: f64 = std.math.inf(f64);
        for (placed.items) |p| {
            if (p.pane == from) continue;
            const o = p.rect;
            // Edge distance along the move axis (negative means the pane lies the other way), then
            // the overlap on the other axis.
            const gap: f64, const overlap: bool, const off: f64 = switch (side) {
                .right => .{ o.x - (r.x + r.w), o.y < r.y + r.h and o.y + o.h > r.y, @abs((o.y + o.h / 2) - (r.y + r.h / 2)) },
                .left => .{ r.x - (o.x + o.w), o.y < r.y + r.h and o.y + o.h > r.y, @abs((o.y + o.h / 2) - (r.y + r.h / 2)) },
                .down => .{ o.y - (r.y + r.h), o.x < r.x + r.w and o.x + o.w > r.x, @abs((o.x + o.w / 2) - (r.x + r.w / 2)) },
                .up => .{ r.y - (o.y + o.h), o.x < r.x + r.w and o.x + o.w > r.x, @abs((o.x + o.w / 2) - (r.x + r.w / 2)) },
            };
            if (gap < 0 or !overlap) continue;
            // Within 2 points counts as a tie, and the earlier pane in reading order wins.
            if (gap < best_gap - 0.5 or (gap <= best_gap + 0.5 and off < best_off - 2)) {
                best = p.pane;
                best_gap = gap;
                best_off = off;
            }
        }
        return best;
    }

    /// A flat node has no split running top to bottom: it can be a chip's height.
    pub fn isFlat(n: *const Node) bool {
        return switch (n.*) {
            .leaf => true,
            .split => |s| s.dir == .horizontal and isFlat(s.a) and isFlat(s.b),
            .section => false,
        };
    }

    /// True when the node's top is a section, so a split here divides sections and not tiles.
    pub fn holdsSections(n: *const Node) bool {
        return switch (n.*) {
            .section => true,
            .split => |s| holdsSections(s.a),
            .leaf => false,
        };
    }

    /// Two tiles trade places (⌥⇧⌘ arrows). The pane ids go with the panes.
    pub fn swapLeaves(self: *Tree, a: Id, b: Id) bool {
        if (a == b) return false;
        const na = findNode(self.root, a) orelse return false;
        const nb = findNode(self.root, b) orelse return false;
        std.mem.swap(Node, na, nb);
        return true;
    }

    /// Moves the tile `src` as `drop` says. A tile that was its section's only one leaves
    /// a slot with `slot_id`. `new_id` and `name` make the section of a `new_section` drop. False when
    /// nothing moved (the board's last tile, a drop on itself, an unknown target).
    pub fn moveLeaf(self: *Tree, src: Id, drop: Drop, slot_id: Id, new_id: Id, name: []const u8) !bool {
        if (!self.isBoard()) return false;
        _ = self.find(src) orelse return false;
        switch (drop) {
            .swap => |other| {
                if (other == src) return false;
                const o = self.find(other) orelse return false;
                if (o.kind != .slot) return self.swapLeaves(src, other);
            },
            .beside => |b| if (b.pane == src or self.find(b.pane) == null) return false,
            .into => |sid| if (self.findSection(sid) == null) return false,
            .new_section => {},
        }
        // Allocate first: nothing leaves the tree until every node needed is in hand.
        const leaf = try self.gpa.create(Node);
        errdefer self.gpa.destroy(leaf);
        var sec_node: ?*Node = null;
        var sec_name: ?[]u8 = null;
        var wrap: ?*Node = null;
        errdefer {
            if (sec_node) |n| self.gpa.destroy(n);
            if (sec_name) |x| self.gpa.free(x);
            if (wrap) |n| self.gpa.destroy(n);
        }
        if (drop == .new_section) {
            sec_name = try self.gpa.dupe(u8, name);
            sec_node = try self.gpa.create(Node);
            wrap = try self.gpa.create(Node);
        }
        const pane = self.take(src, slot_id) orelse {
            self.gpa.destroy(leaf);
            if (sec_name) |x| self.gpa.free(x);
            if (sec_node) |n| self.gpa.destroy(n);
            if (wrap) |n| self.gpa.destroy(n);
            sec_name = null;
            sec_node = null;
            wrap = null;
            return false;
        };
        leaf.* = .{ .leaf = pane };
        switch (drop) {
            .swap => |other| {
                // The other tile is a slot: the moved tile takes its place.
                const node = findNode(self.root, other).?;
                node.* = leaf.*;
                self.gpa.destroy(leaf);
            },
            .beside => |b| {
                defer self.gpa.destroy(leaf);
                const dir: Dir = if (b.side == .left or b.side == .right) .horizontal else .vertical;
                _ = try self.splitAt(b.pane, dir, pane, b.side == .left or b.side == .up);
            },
            .into => |sid| {
                const node = findSectionNode(self.root, sid).?;
                try self.graft(node.section.id, leaf, .horizontal);
            },
            .new_section => |side| {
                sec_node.?.* = .{ .section = .{ .id = new_id, .name = sec_name.?, .child = leaf } };
                const dir: Dir = if (side == .left or side == .right) .horizontal else .vertical;
                const n: f32 = @floatFromInt(flatCount(self.root, dir) + 1);
                const old = wrap.?;
                old.* = self.root.*;
                const before = side == .left or side == .up;
                self.root.* = .{ .split = .{
                    .dir = dir,
                    .ratio = if (before) 1 / n else 1 - 1 / n,
                    .a = if (before) sec_node.? else old,
                    .b = if (before) old else sec_node.?,
                } };
            },
        }
        return true;
    }

    /// How many parts a split of `dir` has at the root once nested splits of the same direction are joined.
    fn flatCount(n: *const Node, dir: Dir) usize {
        return switch (n.*) {
            .split => |s| if (s.dir == dir) flatCount(s.a, dir) + flatCount(s.b, dir) else 1,
            else => 1,
        };
    }

    /// Resize mode (round 2, 3l-A): moves the divider of the nearest split of direction `dir` that holds `target` by
    /// `delta` of its length (positive: right or down). False when no split of that direction holds the pane.
    pub fn resizeBy(self: *Tree, target: Id, dir: Dir, delta: f32) bool {
        return resizeNode(self.root, target, dir, delta);
    }

    fn holds(n: *const Node, id: Id) bool {
        return switch (n.*) {
            .leaf => |p| p.id == id,
            .split => |s| holds(s.a, id) or holds(s.b, id),
            .section => |sec| holds(sec.child, id),
        };
    }

    fn resizeNode(n: *Node, target: Id, dir: Dir, delta: f32) bool {
        switch (n.*) {
            .split => |*s| {
                const in_a = holds(s.a, target);
                if (!in_a and !holds(s.b, target)) return false;
                if (resizeNode(if (in_a) s.a else s.b, target, dir, delta)) return true;
                if (s.dir != dir) return false;
                setRatio(n, s.ratio + delta);
                return true;
            },
            else => return false,
        }
    }

    /// Sets a ratio without the 10 percent floor of `setRatio`, so a tile can shrink to a chip.
    pub fn setRatioFree(node: *Node, ratio: f64) void {
        switch (node.*) {
            .split => |*s| {
                s.ratio = @floatCast(std.math.clamp(ratio, 0.01, 0.99));
                s.pin = .none;
            },
            .leaf, .section => {},
        }
    }

    /// Pins a flat side at a chip's height, keeping the ratio it has now for when the pin goes.
    pub fn setPin(node: *Node, pin: Pin, ratio: f64) void {
        switch (node.*) {
            .split => |*s| {
                s.ratio = @floatCast(std.math.clamp(ratio, 0.01, 0.99));
                s.pin = pin;
            },
            .leaf, .section => {},
        }
    }

    /// Sets the ratio of a split node, kept so that neither side collapses.
    pub fn setRatio(node: *Node, ratio: f64) void {
        switch (node.*) {
            .split => |*s| {
                s.ratio = @floatCast(std.math.clamp(ratio, min_ratio, 1 - min_ratio));
                s.pin = .none;
            },
            .leaf, .section => {},
        }
    }
};

fn leafIds(t: *const Tree, buf: *[8]Id) []Id {
    var list: std.ArrayList(Id) = .empty;
    defer list.deinit(t.gpa);
    t.leaves(&list) catch unreachable;
    @memcpy(buf[0..list.items.len], list.items);
    return buf[0..list.items.len];
}

test "split, neighbor and remove" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, .{ .id = 1 });
    defer t.deinit();
    try t.split(1, .horizontal, .{ .id = 2 });
    try t.split(2, .vertical, .{ .id = 3 });
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ 1, 2, 3 }, leafIds(&t, &buf));
    try std.testing.expectEqual(@as(Id, 2), try t.neighbor(1, 1));
    try std.testing.expectEqual(@as(Id, 3), try t.neighbor(1, -1));
    try std.testing.expect(t.remove(2));
    try std.testing.expectEqualSlices(Id, &.{ 1, 3 }, leafIds(&t, &buf));
    try std.testing.expect(t.remove(1));
    try std.testing.expect(!t.remove(3)); // the last pane stays; the tab closes instead
    try std.testing.expectEqual(@as(usize, 1), t.count());
}

test "layout splits the area with a one point gap" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, .{ .id = 1 });
    defer t.deinit();
    try t.split(1, .horizontal, .{ .id = 2 });
    var out: std.ArrayList(Placed) = .empty;
    defer out.deinit(gpa);
    try t.layout(.{ .x = 0, .y = 0, .w = 101, .h = 50 }, &out);
    try std.testing.expectEqual(@as(f64, 50), out.items[0].rect.w);
    try std.testing.expectEqual(@as(f64, 51), out.items[1].rect.x);
    try std.testing.expectEqual(@as(f64, 50), out.items[1].rect.w);
}

test "split before puts the new pane first" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, .{ .id = 1 });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2 }, true);
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ 2, 1 }, leafIds(&t, &buf));
}

test "directional moves follow the rectangles" {
    const gpa = std.testing.allocator;
    // 1 | (2 over 3), then 4 splits 1 to its left.
    var t = try Tree.init(gpa, .{ .id = 1 });
    defer t.deinit();
    try t.split(1, .horizontal, .{ .id = 2 });
    try t.split(2, .vertical, .{ .id = 3 });
    try std.testing.expectEqual(@as(?Id, 2), try t.directional(1, .right));
    try std.testing.expectEqual(@as(?Id, 3), try t.directional(2, .down));
    try std.testing.expectEqual(@as(?Id, 2), try t.directional(3, .up));
    try std.testing.expectEqual(@as(?Id, 1), try t.directional(3, .left));
    try std.testing.expectEqual(@as(?Id, null), try t.directional(1, .left));
    try std.testing.expectEqual(@as(?Id, null), try t.directional(2, .up));
    _ = try t.splitAt(1, .horizontal, .{ .id = 4 }, true);
    try std.testing.expectEqual(@as(?Id, 1), try t.directional(4, .right));
    try std.testing.expectEqual(@as(?Id, 4), try t.directional(1, .left));
}

test "divider ratio is clamped and read back from layout" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, .{ .id = 1 });
    defer t.deinit();
    try t.split(1, .horizontal, .{ .id = 2 });
    var out: std.ArrayList(Placed) = .empty;
    defer out.deinit(gpa);
    var divs: std.ArrayList(Divider) = .empty;
    defer divs.deinit(gpa);
    try t.layoutDividers(.{ .x = 0, .y = 0, .w = 1001, .h = 50 }, &out, &divs);
    try std.testing.expectEqual(@as(usize, 1), divs.items.len);
    try std.testing.expectEqual(@as(f64, 500), divs.items[0].line.x);
    // Dragging to x = 301 means 30 percent of the usable width.
    const r = ratioAt(divs.items[0], 300.5);
    try std.testing.expectApproxEqAbs(@as(f64, 0.3), r, 0.001);
    Tree.setRatio(divs.items[0].node, 0.01);
    try std.testing.expectEqual(@as(f32, 0.1), t.root.split.ratio);
    Tree.setRatio(divs.items[0].node, 5);
    try std.testing.expectEqual(@as(f32, 0.9), t.root.split.ratio);
}

fn slotAt(id: Id) Pane {
    return .{ .id = id, .kind = .slot };
}

test "a board lays its section header and inset out around the tiles" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "Section 1", slotAt(1));
    defer t.deinit();
    try std.testing.expect(t.isBoard());
    var out: std.ArrayList(Placed) = .empty;
    defer out.deinit(gpa);
    var divs: std.ArrayList(Divider) = .empty;
    defer divs.deinit(gpa);
    var secs: std.ArrayList(SectionRect) = .empty;
    defer secs.deinit(gpa);
    try t.layoutBoard(.{ .x = 0, .y = 0, .w = 400, .h = 300 }, &out, &divs, &secs);
    try std.testing.expectEqual(@as(usize, 1), secs.items.len);
    try std.testing.expectEqual(@as(f64, 400), secs.items[0].rect.w);
    try std.testing.expectEqual(@as(f64, section_header), out.items[0].rect.y);
    try std.testing.expectEqual(@as(f64, 400 - 2 * section_inset), out.items[0].rect.w);
    try std.testing.expectEqual(@as(f64, 300 - section_header - section_inset), out.items[0].rect.h);
}

test "sections split side by side, in reading order, and the last one cannot go" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", slotAt(1));
    defer t.deinit();
    try t.splitSection(10, .horizontal, 11, "B", slotAt(2), false);
    try t.splitSection(10, .horizontal, 12, "C", slotAt(3), true); // before A
    var ids: std.ArrayList(Id) = .empty;
    defer ids.deinit(gpa);
    try t.sectionIds(&ids);
    try std.testing.expectEqualSlices(Id, &.{ 12, 10, 11 }, ids.items);
    try std.testing.expectEqual(@as(usize, 3), t.count());
    try std.testing.expectEqual(@as(Id, 11), t.sectionOf(2).?.id);
    try std.testing.expectEqualStrings("B", t.findSection(11).?.name);
    try std.testing.expect(t.removeSection(10));
    try std.testing.expect(t.removeSection(12));
    try std.testing.expect(!t.removeSection(11)); // only one left
    try std.testing.expectEqual(@as(usize, 1), t.count());
}

test "merging a section puts its tiles under the target's and drops it" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", slotAt(1));
    defer t.deinit();
    try t.splitSection(10, .horizontal, 11, "B", slotAt(2), false);
    try std.testing.expect(!(try t.mergeSection(10, 10)));
    // Both hold only a slot: the source goes, the target keeps its slot.
    try std.testing.expect(try t.mergeSection(11, 10));
    try std.testing.expectEqual(@as(usize, 1), t.count());
    // Two sections with a terminal each end up as one section with two tiles.
    var t2 = try Tree.initBoard(gpa, 20, "A", .{ .id = 1, .kind = .terminal });
    defer t2.deinit();
    try t2.splitSection(20, .horizontal, 21, "B", .{ .id = 2, .kind = .terminal }, false);
    try std.testing.expect(try t2.mergeSection(21, 20));
    var ids: std.ArrayList(Id) = .empty;
    defer ids.deinit(gpa);
    try t2.leaves(&ids);
    try std.testing.expectEqualSlices(Id, &.{ 1, 2 }, ids.items);
    try std.testing.expect(t2.findSection(21) == null);
    try std.testing.expectEqual(@as(Id, 20), t2.sectionOf(2).?.id);
}

test "closing the only tile of a section leaves a slot, closing the slot takes the section away" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", .{ .id = 1, .cwd = try gpa.dupe(u8, "/tmp") });
    defer t.deinit();
    try t.splitSection(10, .horizontal, 11, "B", slotAt(2), false);
    try std.testing.expectEqual(Tree.Closed.slotted, t.closeLeaf(1));
    try std.testing.expectEqual(Kind.slot, t.find(1).?.kind);
    try std.testing.expect(t.find(1).?.cwd == null);
    try std.testing.expectEqual(Tree.Closed.removed, t.closeLeaf(1)); // the slot: section A goes
    try std.testing.expect(t.findSection(10) == null);
    try std.testing.expectEqual(Tree.Closed.last, t.closeLeaf(2)); // the board's only slot
    try std.testing.expectEqual(Tree.Closed.missing, t.closeLeaf(99));
}

test "tiles split inside a section and close back to the sibling" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", slotAt(1));
    defer t.deinit();
    try t.split(1, .vertical, slotAt(2));
    try std.testing.expectEqual(@as(usize, 2), t.count());
    try std.testing.expectEqual(Tree.Closed.removed, t.closeLeaf(2));
    try std.testing.expectEqual(@as(usize, 1), t.count());
    try std.testing.expectEqual(@as(Id, 10), t.sectionOf(1).?.id);
}

test "convert gives a slot its content and take leaves a slot behind" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", slotAt(1));
    defer t.deinit();
    try t.convert(1, .file, null, "/tmp/a.txt");
    try std.testing.expectEqual(Kind.file, t.find(1).?.kind);
    try std.testing.expectEqualStrings("/tmp/a.txt", t.find(1).?.path.?);
    try t.splitSection(10, .horizontal, 11, "B", slotAt(2), false);
    const p = t.take(1, 50).?;
    defer freePane(gpa, p);
    try std.testing.expectEqualStrings("/tmp/a.txt", p.path.?);
    try std.testing.expectEqual(@as(Id, 1), p.id);
    try std.testing.expectEqual(Kind.slot, t.find(50).?.kind); // the section keeps a slot with a new id
    try std.testing.expect(t.find(1) == null);
    // the board's last tile does not leave
    _ = t.closeLeaf(50);
    try std.testing.expect(t.take(2, 51) == null);
}

test "graft puts another tab's panes into a section" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", slotAt(1));
    defer t.deinit();
    var other = try Tree.init(gpa, .{ .id = 5, .cwd = try gpa.dupe(u8, "/x") });
    try other.split(5, .horizontal, .{ .id = 6 });
    try t.graft(10, other.root, .horizontal);
    try std.testing.expect(t.find(1) == null); // the slot made way
    try std.testing.expectEqual(@as(usize, 2), t.count());
    try std.testing.expectEqual(@as(Id, 10), t.sectionOf(6).?.id);
    // a second graft goes beside the first
    const more = try Tree.init(gpa, .{ .id = 7 });
    try t.graft(10, more.root, .vertical);
    try std.testing.expectEqual(@as(usize, 3), t.count());
}

test "a pinned side keeps a chip's height at any size" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .vertical, .{ .id = 2, .kind = .slot }, false);
    Tree.setPin(t.root.section.child, .a, 0.05);
    for ([_]f64{ 400, 900 }) |h| {
        var placed: std.ArrayList(Placed) = .empty;
        defer placed.deinit(gpa);
        try t.layout(.{ .x = 0, .y = 0, .w = 500, .h = h }, &placed);
        try std.testing.expectEqual(look.z(look.board.chip), placed.items[0].rect.h);
    }
    // a free ratio unpins
    Tree.setRatioFree(t.root.section.child, 0.5);
    try std.testing.expectEqual(Pin.none, t.root.section.child.split.pin);
}

test "a slot opened in a pulled room sits between the old sides" {
    const gpa = std.testing.allocator;
    var t = try Tree.initBoard(gpa, 10, "A", .{ .id = 1, .kind = .slot });
    defer t.deinit();
    _ = try t.splitAt(1, .horizontal, .{ .id = 2, .kind = .slot }, false);
    try t.openSlot(t.root.section.child, true, 0.5, .{ .id = 3, .kind = .slot });
    var ids: std.ArrayList(Id) = .empty;
    defer ids.deinit(gpa);
    try t.leaves(&ids);
    try std.testing.expectEqualSlices(Id, &.{ 1, 3, 2 }, ids.items);
}

test "resize mode moves the nearest divider of the arrow's direction" {
    const gpa = std.testing.allocator;
    var t = try Tree.init(gpa, .{ .id = 1 });
    defer t.deinit();
    try t.split(1, .horizontal, .{ .id = 2 });
    try t.split(2, .vertical, .{ .id = 3 });
    // Pane 2 sits in the right half, above pane 3: left and right move the outer divider, up and down the inner one.
    try std.testing.expect(t.resizeBy(2, .horizontal, 0.1));
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), t.root.split.ratio, 0.001);
    try std.testing.expect(t.resizeBy(2, .vertical, -0.1));
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), t.root.split.b.split.ratio, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.6), t.root.split.ratio, 0.001);
    // Pane 1 has no vertical split around it, and the ratio never passes the floor.
    try std.testing.expect(!t.resizeBy(1, .vertical, 0.1));
    for (0..20) |_| _ = t.resizeBy(1, .horizontal, 0.1);
    try std.testing.expect(t.root.split.ratio <= 1 - min_ratio + 0.001);
}
