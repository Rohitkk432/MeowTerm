//! The tab model of one window. Pure Zig, no AppKit or Ghostty. A window holds one ordered list of
//! items, and each item is either a tab or a group that owns its tabs. A tab therefore has exactly
//! one place, a group is always contiguous, and no repair pass exists.
const std = @import("std");
const titlefollow = @import("titlefollow.zig");
const panes = @import("panes.zig");
const boardhist = @import("boardhist.zig");
const fileindex = @import("fileindex.zig");

pub const Id = u64;
pub const Dir = panes.Dir;
pub const color_count = 8;
pub const closed_limit = 20;

pub const Tab = struct {
    id: Id,
    /// Set by a rename. Always beats the title the shell sets (T5, T6).
    user_title: ?[]u8 = null,
    icon: ?[]u8 = null,
    color: ?u8 = null,
    badge: bool = false,
    /// Pinned tabs form a block at the top of the item list, outside any group (`normalizePins`).
    pinned: bool = false,
    panes: panes.Tree,
    active_pane: Id,

    /// A board (R6): sections of tiles instead of one pane tree.
    pub fn isBoard(self: *const Tab) bool {
        return self.panes.isBoard();
    }

    /// A file tab opened by a single click, shown in italics until it is kept.
    pub fn isPreview(self: *const Tab) bool {
        return self.panes.root.* == .leaf and self.panes.root.leaf.kind == .file and self.panes.root.leaf.preview;
    }

    /// A file pane in the tab has edits that are not saved: the close mark becomes a dot.
    pub fn isDirty(self: *const Tab) bool {
        return self.panes.anyDirty();
    }

    /// What the sidebar mark shows: a board, a file (its active pane is one), or a terminal.
    pub fn kind(self: *const Tab) enum { terminal, file, board } {
        if (self.isBoard()) return .board;
        const p = self.panes.find(self.active_pane) orelse return .terminal;
        return if (p.kind == .file) .file else .terminal;
    }
};

pub const Group = struct {
    id: Id,
    name: []u8,
    color: u8,
    icon: ?[]u8 = null,
    folded: bool = false,
    tabs: std.ArrayList(Tab) = .empty,
};

pub const Item = union(enum) { tab: Tab, group: Group };

pub const Row = union(enum) { header: Id, tab: Id };

/// Where a dragged tab lands. `top` is a gap index in the item list, `group` a gap index in a group.
pub const Place = union(enum) {
    top: usize,
    group: struct { id: Id, index: usize },
};

const Loc = struct { item: usize, sub: ?usize };

pub const Closed = struct {
    user_title: ?[]u8,
    icon: ?[]u8,
    color: ?u8,
    cwd: ?[]u8,
    /// A closed file tab comes back as the same file.
    path: ?[]u8 = null,
    /// A closed board comes back with its sections, tiles' folders and files; its shells start again.
    board: ?panes.Tree = null,
    group: Id,
    item_index: usize,
    sub_index: usize,
};

pub const Created = struct { tab: Id, pane: Id };

/// The `tab-title` config key. A rename always wins over it.
pub const TitleMode = enum { terminal, cwd, command };
pub var title_mode: TitleMode = .terminal;

pub const NewOpts = struct {
    cwd: ?[]const u8 = null,
    group: ?Id = null,
    where: enum { end, after_active } = .end,
    /// False leaves the active tab as it is (a script opening tabs in the background, DESIGN Phase 4 check 2).
    focus: bool = true,
};

/// A shell of the bottom panel (R3). It is a pane that belongs to the window, not to a tab.
pub const Shell = struct { pane: panes.Pane, name: ?[]u8 = null };

pub const Panel = struct {
    visible: bool = false,
    /// Points; 0 means automatic (see geometry.panelHeight).
    height: f64 = 0,
    maximized: bool = false,
    shells: std.ArrayList(Shell) = .empty,
    /// Pane id of the shell that shows.
    active: Id = 0,
};

/// Tab, pane and group ids are unique in the whole process, so a script can name a tab without
/// naming its window (DESIGN section 7).
var global_next_id: Id = 1;

pub const CloseResult = struct { tab_closed: bool, window_empty: bool };

pub const Window = struct {
    gpa: std.mem.Allocator,
    items: std.ArrayList(Item) = .empty,
    active: Id = 0,
    closed: std.ArrayList(Closed) = .empty,
    /// R1: the folder this window belongs to. Null for a plain window.
    folder: ?[]u8 = null,
    panel: Panel = .{},

    pub fn init(gpa: std.mem.Allocator) Window {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Window) void {
        for (self.items.items) |*it| switch (it.*) {
            .tab => |*t| freeTab(self.gpa, t),
            .group => |*g| freeGroup(self.gpa, g),
        };
        self.items.deinit(self.gpa);
        for (self.closed.items) |*c| freeClosed(self.gpa, c);
        self.closed.deinit(self.gpa);
        if (self.folder) |f| self.gpa.free(f);
        for (self.panel.shells.items) |*sh| freeShell(self.gpa, sh);
        self.panel.shells.deinit(self.gpa);
    }

    // Lookup

    pub fn newId(_: *Window) Id {
        defer global_next_id += 1;
        return global_next_id;
    }

    pub fn locate(self: *const Window, id: Id) ?Loc {
        for (self.items.items, 0..) |it, i| switch (it) {
            .tab => |t| if (t.id == id) return .{ .item = i, .sub = null },
            .group => |g| for (g.tabs.items, 0..) |t, j| if (t.id == id) return .{ .item = i, .sub = j },
        };
        return null;
    }

    pub fn tab(self: *const Window, id: Id) ?*Tab {
        const loc = self.locate(id) orelse return null;
        return self.tabAt(loc);
    }

    fn tabAt(self: *const Window, loc: Loc) *Tab {
        const it = &self.items.items[loc.item];
        return if (loc.sub) |j| &it.group.tabs.items[j] else &it.tab;
    }

    fn groupIndex(self: *const Window, id: Id) ?usize {
        for (self.items.items, 0..) |it, i| if (it == .group and it.group.id == id) return i;
        return null;
    }

    pub fn group(self: *const Window, id: Id) ?*Group {
        const i = self.groupIndex(id) orelse return null;
        return &self.items.items[i].group;
    }

    /// The group that owns a tab, or null for a top-level tab.
    pub fn groupOf(self: *const Window, id: Id) ?Id {
        const loc = self.locate(id) orelse return null;
        if (loc.sub == null) return null;
        return self.items.items[loc.item].group.id;
    }

    pub fn tabOfPane(self: *const Window, pane_id: Id) ?Id {
        for (self.items.items) |it| switch (it) {
            .tab => |t| if (t.panes.find(pane_id) != null) return t.id,
            .group => |g| for (g.tabs.items) |t| if (t.panes.find(pane_id) != null) return t.id,
        };
        return null;
    }

    pub fn paneRef(self: *const Window, pane_id: Id) ?*panes.Pane {
        if (self.panelShell(pane_id)) |sh| return &sh.pane;
        const t = self.tab(self.tabOfPane(pane_id) orelse return null) orelse return null;
        return t.panes.find(pane_id);
    }

    // Folder and bottom panel

    pub fn setFolder(self: *Window, path: ?[]const u8) !void {
        const fresh: ?[]u8 = if (path) |p| try self.gpa.dupe(u8, p) else null;
        if (self.folder) |old| self.gpa.free(old);
        self.folder = fresh;
    }

    pub fn panelShell(self: *const Window, pane_id: Id) ?*Shell {
        for (self.panel.shells.items) |*sh| if (sh.pane.id == pane_id) return sh;
        return null;
    }

    /// Adds a shell, makes it the active one and shows the panel.
    pub fn newShell(self: *Window, cwd: ?[]const u8) !Id {
        const dir: ?[]u8 = if (cwd) |s| try self.gpa.dupe(u8, s) else null;
        errdefer if (dir) |d| self.gpa.free(d);
        const id = self.newId();
        try self.panel.shells.append(self.gpa, .{ .pane = .{ .id = id, .cwd = dir } });
        self.panel.active = id;
        self.panel.visible = true;
        return id;
    }

    /// Removes a shell. The panel hides when none is left. False when there is no such shell.
    pub fn closeShell(self: *Window, pane_id: Id) bool {
        for (self.panel.shells.items, 0..) |*sh, i| {
            if (sh.pane.id != pane_id) continue;
            freeShell(self.gpa, sh);
            _ = self.panel.shells.orderedRemove(i);
            if (self.panel.active == pane_id) {
                const n = self.panel.shells.items.len;
                self.panel.active = if (n == 0) 0 else self.panel.shells.items[@min(i, n - 1)].pane.id;
            }
            if (self.panel.shells.items.len == 0) {
                self.panel.visible = false;
                self.panel.maximized = false;
            }
            return true;
        }
        return false;
    }

    pub fn renameShell(self: *Window, pane_id: Id, name: []const u8) !void {
        const sh = self.panelShell(pane_id) orelse return;
        const fresh: ?[]u8 = if (name.len == 0) null else try self.gpa.dupe(u8, name);
        if (sh.name) |old| self.gpa.free(old);
        sh.name = fresh;
    }

    pub fn shellTitle(self: *const Window, pane_id: Id) []const u8 {
        const sh = self.panelShell(pane_id) orelse return "Terminal";
        if (sh.name) |n| return n;
        if (sh.pane.title) |t| if (t.len > 0) return t;
        if (sh.pane.cwd) |c| if (c.len > 0) return std.fs.path.basename(c);
        return "Terminal";
    }

    pub fn tabCount(self: *const Window) usize {
        var n: usize = 0;
        for (self.items.items) |it| switch (it) {
            .tab => n += 1,
            .group => |g| n += g.tabs.items.len,
        };
        return n;
    }

    /// Index of a tab counting every tab, hidden or not, in order.
    pub fn flatIndex(self: *const Window, id: Id) ?usize {
        var n: usize = 0;
        for (self.items.items) |it| switch (it) {
            .tab => |t| {
                if (t.id == id) return n;
                n += 1;
            },
            .group => |g| for (g.tabs.items) |t| {
                if (t.id == id) return n;
                n += 1;
            },
        };
        return null;
    }

    pub fn tabAtFlat(self: *const Window, index: usize) ?Id {
        var n: usize = 0;
        for (self.items.items) |it| switch (it) {
            .tab => |t| {
                if (n == index) return t.id;
                n += 1;
            },
            .group => |g| for (g.tabs.items) |t| {
                if (n == index) return t.id;
                n += 1;
            },
        };
        return null;
    }

    /// Path of the file a tab shows, or null for a terminal or board.
    pub fn filePathOf(self: *const Window, id: Id) ?[]const u8 {
        const t = self.tab(id) orelse return null;
        if (t.isBoard()) return null;
        const p = t.panes.find(t.active_pane) orelse return null;
        return if (p.kind == .file) p.path else null;
    }

    /// the reference design `TabItem.duplicateParent`: when file tabs share a name, the nearest folder that tells this one
    /// apart from the others, "phase-08" or ".../phase-08" when the folders between are shared.
    pub fn duplicateParent(self: *const Window, id: Id, buf: []u8) ?[]const u8 {
        const mine = self.filePathOf(id) orelse return null;
        var others: [64][]const u8 = undefined;
        var n: usize = 0;
        for (self.items.items) |it| switch (it) {
            .tab => |t| self.collectSame(t.id, id, mine, &others, &n),
            .group => |g| for (g.tabs.items) |t| self.collectSame(t.id, id, mine, &others, &n),
        };
        return parentLabel(buf, mine, others[0..n]);
    }

    fn collectSame(self: *const Window, other: Id, id: Id, mine: []const u8, out: *[64][]const u8, n: *usize) void {
        if (other == id or n.* >= out.len) return;
        const p = self.filePathOf(other) orelse return;
        if (std.mem.eql(u8, p, mine) or !std.mem.eql(u8, std.fs.path.basename(p), std.fs.path.basename(mine))) return;
        out[n.*] = p;
        n.* += 1;
    }

    // Titles

    pub fn displayTitle(self: *const Window, id: Id) []const u8 {
        const t = self.tab(id) orelse return "Terminal";
        if (t.user_title) |s| return s;
        if (t.isBoard()) return "Board";
        const p = t.panes.find(t.active_pane) orelse return "Terminal";
        if (p.kind == .file) return if (p.path) |f| std.fs.path.basename(f) else "File";
        const shell: ?[]const u8 = if (p.title) |s| (if (s.len > 0) titlefollow.cut(s) else null) else null;
        const folder: ?[]const u8 = if (p.cwd) |s| (if (s.len > 0) std.fs.path.basename(s) else null) else null;
        return switch (title_mode) {
            .terminal => shell orelse folder orelse "Terminal",
            .cwd => folder orelse shell orelse "Terminal",
            // shortcut: Ghostty reports the running command as the shell title (shell integration), so this is the
            // title without the folder fallback; upgrade when a real command source exists.
            .command => shell orelse "Terminal",
        };
    }

    pub fn activeCwd(self: *const Window, id: Id) ?[]const u8 {
        const t = self.tab(id) orelse return null;
        const p = t.panes.find(t.active_pane) orelse return null;
        // A file tab starts new tabs in the file's folder.
        if (p.kind == .file) return if (p.path) |f| std.fs.path.dirname(f) else null;
        return p.cwd;
    }

    /// An empty string clears the rename and the shell's title shows again.
    pub fn setUserTitle(self: *Window, id: Id, title: ?[]const u8) !void {
        const t = self.tab(id) orelse return;
        const fresh: ?[]u8 = if (title) |s| (if (s.len == 0) null else try self.gpa.dupe(u8, s)) else null;
        if (t.user_title) |old| self.gpa.free(old);
        t.user_title = fresh;
    }

    pub fn setPaneTitle(self: *Window, pane_id: Id, title: []const u8) !void {
        const p = self.paneRef(pane_id) orelse return;
        if (p.title) |old| if (std.mem.eql(u8, old, title)) return;
        // Control bytes in a title (an escape sequence) never reach a row: they become spaces.
        const fresh = try self.gpa.dupe(u8, title);
        _ = titlefollow.clean(fresh, fresh);
        if (p.title) |old| self.gpa.free(old);
        p.title = fresh;
    }

    pub fn setPaneCwd(self: *Window, pane_id: Id, cwd: []const u8) !void {
        const p = self.paneRef(pane_id) orelse return;
        const fresh = try self.gpa.dupe(u8, cwd);
        if (p.cwd) |old| self.gpa.free(old);
        p.cwd = fresh;
    }

    pub fn setIcon(self: *Window, id: Id, icon: ?[]const u8) !void {
        const t = self.tab(id) orelse return;
        const fresh: ?[]u8 = if (icon) |s| (if (s.len == 0) null else try self.gpa.dupe(u8, s)) else null;
        if (t.icon) |old| self.gpa.free(old);
        t.icon = fresh;
    }

    pub fn setColor(self: *Window, id: Id, color: ?u8) void {
        const t = self.tab(id) orelse return;
        t.color = if (color) |c| c % color_count else null;
    }

    // Tabs

    fn makeTab(self: *Window, cwd: ?[]const u8) !Tab {
        const pane_id = self.newId();
        const dir: ?[]u8 = if (cwd) |s| try self.gpa.dupe(u8, s) else null;
        errdefer if (dir) |d| self.gpa.free(d);
        const tree = try panes.Tree.init(self.gpa, .{ .id = pane_id, .cwd = dir });
        return .{ .id = self.newId(), .panes = tree, .active_pane = pane_id };
    }

    fn makeFileTab(self: *Window, path: []const u8, preview: bool) !Tab {
        const pane_id = self.newId();
        const dup = try self.gpa.dupe(u8, path);
        errdefer self.gpa.free(dup);
        const tree = try panes.Tree.init(self.gpa, .{ .id = pane_id, .kind = .file, .path = dup, .preview = preview });
        return .{ .id = self.newId(), .panes = tree, .active_pane = pane_id };
    }

    /// Puts a finished tab in its place (the group, after the active tab, or at the end) and selects it.
    fn placeTab(self: *Window, t: Tab, opts: NewOpts) !void {
        const was_empty = self.active == 0;
        const id = t.id;
        if (opts.group) |gid| {
            const g = self.group(gid) orelse return error.NoSuchGroup;
            try g.tabs.append(self.gpa, t);
        } else if (opts.where == .after_active and self.locate(self.active) != null) {
            const loc = self.locate(self.active).?;
            if (loc.sub) |j| {
                try self.items.items[loc.item].group.tabs.insert(self.gpa, j + 1, t);
            } else try self.items.insert(self.gpa, loc.item + 1, .{ .tab = t });
        } else try self.items.append(self.gpa, .{ .tab = t });
        self.normalizePins();
        if (opts.focus or was_empty) self.select(id);
    }

    /// The tab that shows `path` as a file pane, if any, with that pane.
    fn fileTabOf(self: *const Window, path: []const u8) ?struct { tab: Id, pane: Id } {
        for (self.items.items) |it| switch (it) {
            .tab => |t| if (filePaneIn(&t, path)) |p| return .{ .tab = t.id, .pane = p },
            .group => |g| for (g.tabs.items) |t| if (filePaneIn(&t, path)) |p| return .{ .tab = t.id, .pane = p },
        };
        return null;
    }

    fn filePaneIn(t: *const Tab, path: []const u8) ?Id {
        var leaves: std.ArrayList(Id) = .empty;
        defer leaves.deinit(t.panes.gpa);
        t.panes.leaves(&leaves) catch return null;
        for (leaves.items) |pid| {
            const p = t.panes.find(pid) orelse continue;
            if (p.kind == .file and p.path != null and std.mem.eql(u8, p.path.?, path)) return pid;
        }
        return null;
    }

    /// A preview file tab that a single click may replace.
    fn previewTab(self: *const Window) ?struct { tab: Id, pane: Id } {
        for (self.items.items) |it| switch (it) {
            .tab => |t| if (previewPaneIn(&t)) |p| return .{ .tab = t.id, .pane = p },
            .group => |g| for (g.tabs.items) |t| if (previewPaneIn(&t)) |p| return .{ .tab = t.id, .pane = p },
        };
        return null;
    }

    fn previewPaneIn(t: *const Tab) ?Id {
        if (t.panes.root.* != .leaf) return null;
        const p = t.panes.root.leaf;
        return if (p.kind == .file and p.preview and !p.dirty) p.id else null;
    }

    pub const Opened = struct { tab: Id, pane: Id, fresh: bool };

    /// Opens a file in a tab (R5). A file that is open already is selected; `keep` makes it a kept tab. A
    /// single click opens a preview that the next preview replaces in place, unless the preview has edits.
    pub fn openFile(self: *Window, path: []const u8, keep: bool, opts: NewOpts) !Opened {
        if (self.fileTabOf(path)) |f| {
            self.select(f.tab);
            self.setActivePane(f.tab, f.pane);
            if (keep) if (self.paneRef(f.pane)) |p| {
                p.preview = false;
            };
            return .{ .tab = f.tab, .pane = f.pane, .fresh = false };
        }
        if (!keep) if (self.previewTab()) |pv| {
            const p = self.paneRef(pv.pane).?;
            const fresh = try self.gpa.dupe(u8, path);
            if (p.path) |old| self.gpa.free(old);
            p.path = fresh;
            self.select(pv.tab);
            return .{ .tab = pv.tab, .pane = pv.pane, .fresh = true };
        };
        var t = try self.makeFileTab(path, !keep);
        errdefer freeTab(self.gpa, &t);
        const out = Opened{ .tab = t.id, .pane = t.active_pane, .fresh = true };
        try self.placeTab(t, opts);
        return out;
    }

    /// Keeps a preview tab (a double click on it, or its first edit).
    pub fn keepOpen(self: *Window, tab_id: Id) void {
        const t = self.tab(tab_id) orelse return;
        var leaves: std.ArrayList(Id) = .empty;
        defer leaves.deinit(self.gpa);
        t.panes.leaves(&leaves) catch return;
        for (leaves.items) |pid| if (t.panes.find(pid)) |p| {
            p.preview = false;
        };
    }

    pub fn setDirty(self: *Window, pane_id: Id, dirty: bool) void {
        const p = self.paneRef(pane_id) orelse return;
        p.dirty = dirty;
        if (dirty) p.preview = false;
    }

    /// Every file pane with unsaved edits, as pane ids.
    pub fn dirtyPanes(self: *const Window, out: *std.ArrayList(Id)) !void {
        for (self.items.items) |it| switch (it) {
            .tab => |t| try dirtyIn(&t, out),
            .group => |g| for (g.tabs.items) |t| try dirtyIn(&t, out),
        };
    }

    /// the reference design `Workspace.hasUnsavedFiles`: the Explorer button shows a point while this holds.
    pub fn hasUnsaved(self: *const Window) bool {
        for (self.items.items) |it| switch (it) {
            .tab => |t| if (tabDirty(&t)) return true,
            .group => |g| for (g.tabs.items) |t| if (tabDirty(&t)) return true,
        };
        return false;
    }

    fn tabDirty(t: *const Tab) bool {
        var leaves: std.ArrayList(Id) = .empty;
        defer leaves.deinit(t.panes.gpa);
        t.panes.leaves(&leaves) catch return false;
        for (leaves.items) |pid| if (t.panes.find(pid)) |p| if (p.kind == .file and p.dirty) return true;
        return false;
    }

    fn dirtyIn(t: *const Tab, out: *std.ArrayList(Id)) !void {
        var leaves: std.ArrayList(Id) = .empty;
        defer leaves.deinit(t.panes.gpa);
        try t.panes.leaves(&leaves);
        for (leaves.items) |pid| if (t.panes.find(pid)) |p| if (p.kind == .file and p.dirty) try out.append(t.panes.gpa, pid);
    }

    /// A file or folder moved on disk (Rename in the explorer): every file pane under the old path follows.
    pub fn pathMoved(self: *Window, old: []const u8, new: []const u8) !void {
        for (self.items.items) |*it| switch (it.*) {
            .tab => |*t| try movedIn(self.gpa, t, old, new),
            .group => |*g| for (g.tabs.items) |*t| try movedIn(self.gpa, t, old, new),
        };
    }

    fn movedIn(gpa: std.mem.Allocator, t: *Tab, old: []const u8, new: []const u8) !void {
        var leaves: std.ArrayList(Id) = .empty;
        defer leaves.deinit(gpa);
        try t.panes.leaves(&leaves);
        for (leaves.items) |pid| {
            const p = t.panes.find(pid) orelse continue;
            if (p.kind != .file) continue;
            const path = p.path orelse continue;
            const same = std.mem.eql(u8, path, old);
            const under = path.len > old.len and std.mem.startsWith(u8, path, old) and path[old.len] == '/';
            if (!same and !under) continue;
            const fresh = try std.mem.concat(gpa, u8, &.{ new, path[old.len..] });
            gpa.free(path);
            p.path = fresh;
        }
    }

    // Boards (R6)

    /// A board with one section and one slot, in a tab.
    pub fn newBoard(self: *Window, opts: NewOpts) !Created {
        const slot_id = self.newId();
        const section_id = self.newId();
        const tree = try panes.Tree.initBoard(self.gpa, section_id, "Section 1", .{ .id = slot_id, .kind = .slot });
        var t = Tab{ .id = self.newId(), .panes = tree, .active_pane = slot_id };
        errdefer freeTab(self.gpa, &t);
        const created = Created{ .tab = t.id, .pane = slot_id };
        try self.placeTab(t, opts);
        return created;
    }

    fn boardOf(self: *Window, tab_id: Id) !*Tab {
        const t = self.tab(tab_id) orelse return error.NoSuchTab;
        if (!t.isBoard()) return error.NotABoard;
        return t;
    }

    /// A new empty section beside `near` (a section id). Returns its id.
    pub fn addSection(self: *Window, tab_id: Id, near: Id, dir: Dir, before: bool) !Id {
        const t = try self.boardOf(tab_id);
        var sec_ids: std.ArrayList(Id) = .empty;
        defer sec_ids.deinit(self.gpa);
        try t.panes.sectionIds(&sec_ids);
        var name_buf: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "Section {d}", .{sec_ids.items.len + 1}) catch "Section";
        const sid = self.newId();
        const slot_id = self.newId();
        try t.panes.splitSection(near, dir, sid, name, .{ .id = slot_id, .kind = .slot }, before);
        t.active_pane = slot_id;
        return sid;
    }

    /// Removes a section with its tiles. False when it is the board's only one.
    pub fn removeSection(self: *Window, tab_id: Id, section: Id) !bool {
        const t = try self.boardOf(tab_id);
        if (!t.panes.removeSection(section)) return false;
        if (t.panes.find(t.active_pane) == null) {
            var leaves: std.ArrayList(Id) = .empty;
            defer leaves.deinit(self.gpa);
            try t.panes.leaves(&leaves);
            t.active_pane = leaves.items[0];
        }
        return true;
    }

    /// Merge Into: the tiles of `source` join `target`, and `source` is removed.
    pub fn mergeSection(self: *Window, tab_id: Id, source: Id, target: Id) !bool {
        const t = try self.boardOf(tab_id);
        if (!try t.panes.mergeSection(source, target)) return false;
        if (t.panes.find(t.active_pane) == null) {
            var leaves: std.ArrayList(Id) = .empty;
            defer leaves.deinit(self.gpa);
            try t.panes.leaves(&leaves);
            t.active_pane = leaves.items[0];
        }
        return true;
    }

    pub fn renameSection(self: *Window, tab_id: Id, section: Id, name: []const u8) !void {
        const t = try self.boardOf(tab_id);
        const sec = t.panes.findSection(section) orelse return error.NoSuchSection;
        if (name.len == 0) return;
        const fresh = try self.gpa.dupe(u8, name);
        self.gpa.free(sec.name);
        sec.name = fresh;
    }

    pub fn setSwatch(self: *Window, tab_id: Id, section: Id, swatch: u8) !void {
        const t = try self.boardOf(tab_id);
        const sec = t.panes.findSection(section) orelse return error.NoSuchSection;
        sec.swatch = @min(swatch, 5);
    }

    /// A slot beside a tile (Split Right, Split Down). Returns the slot's pane id.
    pub fn splitTile(self: *Window, tab_id: Id, target: Id, dir: Dir) !Id {
        const t = try self.boardOf(tab_id);
        const pid = self.newId();
        _ = try t.panes.splitAt(target, dir, .{ .id = pid, .kind = .slot }, false);
        t.active_pane = pid;
        return pid;
    }

    /// A layout step on a board: call `stepBegin` before, `stepEnd` after. The step is kept for undo only
    /// when the layout changed.
    pub fn stepBegin(self: *Window, tab_id: Id) void {
        const t = self.boardOf(tab_id) catch return;
        boardhist.push(&t.panes);
    }

    pub fn stepEnd(self: *Window, tab_id: Id) void {
        const t = self.boardOf(tab_id) catch return;
        boardhist.settle(&t.panes);
    }

    /// ⌘Z and ⇧⌘Z on a board.
    pub fn boardUndo(self: *Window, tab_id: Id, forward: bool) !boardhist.Step {
        const t = try self.boardOf(tab_id);
        const r = try boardhist.go(&t.panes, forward);
        if (r == .undone and t.panes.find(t.active_pane) == null) {
            var leaves: std.ArrayList(Id) = .empty;
            defer leaves.deinit(self.gpa);
            try t.panes.leaves(&leaves);
            t.active_pane = leaves.items[0];
        }
        return r;
    }

    /// A tile moved by its header (or `meow board move`). One undo step. False when nothing moved.
    pub fn moveTile(self: *Window, tab_id: Id, src: Id, drop: panes.Drop) !bool {
        const t = try self.boardOf(tab_id);
        var name_buf: [32]u8 = undefined;
        var sids: std.ArrayList(Id) = .empty;
        defer sids.deinit(self.gpa);
        try t.panes.sectionIds(&sids);
        const name = std.fmt.bufPrint(&name_buf, "Section {d}", .{sids.items.len + 1}) catch "Section";
        boardhist.push(&t.panes);
        const moved = t.panes.moveLeaf(src, drop, self.newId(), self.newId(), name) catch |e| {
            boardhist.settle(&t.panes);
            return e;
        };
        boardhist.settle(&t.panes);
        if (moved) t.active_pane = src;
        return moved;
    }

    /// A grip pulled apart on a divider opened room: a slot there. One undo step. The new slot is returned.
    pub fn openRoom(self: *Window, tab_id: Id, node: *panes.Node, forward: bool, ratio: f64) !Id {
        const t = try self.boardOf(tab_id);
        const pid = self.newId();
        boardhist.push(&t.panes);
        t.panes.openSlot(node, forward, ratio, .{ .id = pid, .kind = .slot }) catch |e| {
            boardhist.settle(&t.panes);
            return e;
        };
        boardhist.settle(&t.panes);
        t.active_pane = pid;
        return pid;
    }

    /// A strip tab dropped on a board where `drop` says: its panes join the
    /// section, then its active pane goes where the drop names. One undo step.
    pub fn attachTabAt(self: *Window, src_id: Id, board_id: Id, drop: panes.Drop) !void {
        const board = try self.boardOf(board_id);
        const src = self.tab(src_id) orelse return error.NoSuchTab;
        const pid = src.active_pane;
        const sec = board.panes.sectionForDrop(drop) orelse return error.NoSuchSection;
        var name_buf: [32]u8 = undefined;
        var sids: std.ArrayList(Id) = .empty;
        defer sids.deinit(self.gpa);
        try board.panes.sectionIds(&sids);
        const name = std.fmt.bufPrint(&name_buf, "Section {d}", .{sids.items.len + 1}) catch "Section";
        boardhist.push(&board.panes);
        defer boardhist.settle(&board.panes);
        try self.attachTab(src_id, board_id, sec);
        _ = board.panes.moveLeaf(pid, drop, self.newId(), self.newId(), name) catch {};
        board.active_pane = pid;
    }

    /// A slot gets a shell or a file.
    pub fn fillSlot(self: *Window, tab_id: Id, pane_id: Id, kind: panes.Kind, cwd: ?[]const u8, path: ?[]const u8) !void {
        const t = try self.boardOf(tab_id);
        const p = t.panes.find(pane_id) orelse return error.NoSuchPane;
        if (p.kind != .slot) return error.NotASlot;
        try t.panes.convert(pane_id, kind, cwd, path);
        t.active_pane = pane_id;
    }

    /// Attach to Board: another tab's panes go into a section, in place of its slot or beside its tiles. The
    /// panes keep their ids, so their shells go on running. A board does not go onto a board.
    pub fn attachTab(self: *Window, src_id: Id, board_id: Id, section: Id) !void {
        if (src_id == board_id) return error.SameTab;
        const board = try self.boardOf(board_id);
        const src = self.tab(src_id) orelse return error.NoSuchTab;
        if (src.isBoard()) return error.NotABoard;
        try board.panes.graft(section, src.panes.root, .horizontal);
        board.active_pane = src.active_pane;
        // The panes now belong to the board: free the tab around them, not them.
        const ex = self.extract(src_id).?;
        if (ex.tab.user_title) |x| self.gpa.free(x);
        if (ex.tab.icon) |x| self.gpa.free(x);
        if (self.active == src_id) self.active = 0;
        self.select(board_id);
    }

    /// Move to Its Own Tab: a tile leaves its board and becomes a tab after it. Null when it is the board's last tile.
    pub fn detachTile(self: *Window, board_id: Id, pane_id: Id) !?Created {
        const board = try self.boardOf(board_id);
        const slot_id = self.newId();
        const p = board.panes.take(pane_id, slot_id) orelse return null;
        var tree = panes.Tree.init(self.gpa, p) catch |e| {
            panes.freePane(self.gpa, p);
            return e;
        };
        errdefer tree.deinit();
        if (board.panes.find(board.active_pane) == null) {
            var leaves: std.ArrayList(Id) = .empty;
            defer leaves.deinit(self.gpa);
            try board.panes.leaves(&leaves);
            board.active_pane = leaves.items[0];
        }
        const t = Tab{ .id = self.newId(), .panes = tree, .active_pane = p.id };
        try self.placeTab(t, .{ .where = .after_active });
        return .{ .tab = t.id, .pane = p.id };
    }

    pub fn newTab(self: *Window, opts: NewOpts) !Created {
        var t = try self.makeTab(opts.cwd);
        errdefer freeTab(self.gpa, &t);
        const created = Created{ .tab = t.id, .pane = t.active_pane };
        try self.placeTab(t, opts);
        return created;
    }

    /// Makes a tab current. A tab inside a folded group unfolds it (G3); activity clears.
    pub fn select(self: *Window, id: Id) void {
        const loc = self.locate(id) orelse return;
        self.active = id;
        self.tabAt(loc).badge = false;
        if (loc.sub != null) self.items.items[loc.item].group.folded = false;
    }

    pub fn setActivePane(self: *Window, tab_id: Id, pane_id: Id) void {
        const t = self.tab(tab_id) orelse return;
        if (t.panes.find(pane_id) != null) t.active_pane = pane_id;
    }

    /// Marks a background tab as having activity. The active tab never gets a badge.
    pub fn noteActivity(self: *Window, pane_id: Id) bool {
        const id = self.tabOfPane(pane_id) orelse return false;
        if (id == self.active) return false;
        self.tab(id).?.badge = true;
        return true;
    }

    /// Removes a tab. `remember` puts it on the reopen list; a shell that exited is not remembered (X2).
    pub fn closeTab(self: *Window, id: Id, remember: bool) !CloseResult {
        const loc = self.locate(id) orelse return .{ .tab_closed = false, .window_empty = self.items.items.len == 0 };
        const flat = self.flatIndex(id).?;
        if (remember) try self.pushClosed(loc);
        var ex = self.extract(id).?;
        freeTab(self.gpa, &ex.tab);
        if (self.active == id) {
            self.active = 0;
            const total = self.tabCount();
            if (total > 0) self.select(self.tabAtFlat(@min(flat, total - 1)).?);
        }
        return .{ .tab_closed = true, .window_empty = self.items.items.len == 0 };
    }

    fn pushClosed(self: *Window, loc: Loc) !void {
        const t = self.tabAt(loc);
        // A board keeps a copy of its tree: sections, ratios, folders and files. Its shells start again.
        const kept: ?panes.Tree = if (t.isBoard()) try t.panes.clone() else null;
        errdefer if (kept) |k| {
            var kk = k;
            kk.deinit();
        };
        const user: ?[]u8 = if (t.user_title) |s| try self.gpa.dupe(u8, s) else null;
        errdefer if (user) |s| self.gpa.free(s);
        const icon: ?[]u8 = if (t.icon) |s| try self.gpa.dupe(u8, s) else null;
        errdefer if (icon) |s| self.gpa.free(s);
        const cwd: ?[]u8 = if (self.activeCwd(t.id)) |s| try self.gpa.dupe(u8, s) else null;
        errdefer if (cwd) |s| self.gpa.free(s);
        const file: ?[]u8 = if (t.panes.find(t.active_pane)) |p| (if (p.kind == .file and p.path != null) try self.gpa.dupe(u8, p.path.?) else null) else null;
        errdefer if (file) |s| self.gpa.free(s);
        try self.closed.append(self.gpa, .{
            .user_title = user,
            .icon = icon,
            .color = t.color,
            .cwd = cwd,
            .path = file,
            .board = kept,
            .group = if (loc.sub != null) self.items.items[loc.item].group.id else 0,
            .item_index = loc.item,
            .sub_index = loc.sub orelse 0,
        });
        if (self.closed.items.len > closed_limit) {
            var oldest = self.closed.orderedRemove(0);
            freeClosed(self.gpa, &oldest);
        }
    }

    /// Brings back the last closed tab at its old place: cwd, title, icon and colour, not the process.
    pub fn reopen(self: *Window) !?Created {
        var c = self.closed.pop() orelse return null;
        defer freeClosed(self.gpa, &c);
        var t = if (c.board) |b| blk: {
            // The saved tree moves into the tab; the pane ids come back with it.
            var leaves: std.ArrayList(Id) = .empty;
            defer leaves.deinit(self.gpa);
            try b.leaves(&leaves);
            const board_tab = Tab{ .id = self.newId(), .panes = b, .active_pane = leaves.items[0] };
            c.board = null;
            break :blk board_tab;
        } else if (c.path) |f| try self.makeFileTab(f, false) else try self.makeTab(c.cwd);
        errdefer freeTab(self.gpa, &t);
        t.user_title = c.user_title;
        t.icon = c.icon;
        t.color = c.color;
        c.user_title = null;
        c.icon = null;
        const created = Created{ .tab = t.id, .pane = t.active_pane };
        if (c.group != 0 and self.group(c.group) != null) {
            const g = self.group(c.group).?;
            try g.tabs.insert(self.gpa, @min(c.sub_index, g.tabs.items.len), t);
        } else try self.items.insert(self.gpa, @min(c.item_index, self.items.items.len), .{ .tab = t });
        self.normalizePins();
        self.select(created.tab);
        return created;
    }

    const Extracted = struct {
        tab: Tab,
        /// Item index that disappeared: the tab itself, or its group when it was the last member.
        item_removed: ?usize,
        group: Id,
        sub: usize,
    };

    /// Takes a tab out of its place. An emptied group goes with it, so no group is ever empty.
    fn extract(self: *Window, id: Id) ?Extracted {
        const loc = self.locate(id) orelse return null;
        if (loc.sub) |j| {
            const g = &self.items.items[loc.item].group;
            const gid = g.id;
            const t = g.tabs.orderedRemove(j);
            if (g.tabs.items.len == 0) {
                var gone = self.items.orderedRemove(loc.item).group;
                freeGroup(self.gpa, &gone);
                return .{ .tab = t, .item_removed = loc.item, .group = gid, .sub = j };
            }
            return .{ .tab = t, .item_removed = null, .group = gid, .sub = j };
        }
        const it = self.items.orderedRemove(loc.item);
        return .{ .tab = it.tab, .item_removed = loc.item, .group = 0, .sub = 0 };
    }

    fn insertTab(self: *Window, t: Tab, place: Place) !void {
        switch (place) {
            .top => |g| try self.items.insert(self.gpa, @min(g, self.items.items.len), .{ .tab = t }),
            .group => |p| {
                const g = self.group(p.id) orelse return error.NoSuchGroup;
                try g.tabs.insert(self.gpa, @min(p.index, g.tabs.items.len), t);
            },
        }
    }

    /// Moves a tab to a gap. Indices in `place` count the list as it was before the move.
    pub fn moveTab(self: *Window, id: Id, place: Place) !void {
        const here = self.locate(id) orelse return;
        // A pinned tab stays in the pinned block; a drop on a group does not take it.
        if (self.tabAt(here).pinned and place == .group) return;
        const ex = self.extract(id).?;
        var p = place;
        switch (p) {
            .top => |*g| if (ex.item_removed) |i| {
                if (i < g.*) g.* -= 1;
            },
            .group => |*gp| if (gp.id == ex.group) {
                if (ex.item_removed) |i| {
                    // The tab was alone in the target group; it goes back where the group was.
                    p = .{ .top = i };
                } else if (ex.sub < gp.index) gp.index -= 1;
            },
        }
        self.insertTab(ex.tab, p) catch |e| {
            // Never lose a tab: put it back at the end.
            self.items.append(self.gpa, .{ .tab = ex.tab }) catch {};
            return e;
        };
        self.normalizePins();
        if (self.active == id) self.select(id);
    }

    /// Number of pinned tabs. They are the first items of the list.
    pub fn pinnedCount(self: *const Window) usize {
        var n: usize = 0;
        for (self.items.items) |it| {
            if (it != .tab or !it.tab.pinned) break;
            n += 1;
        }
        return n;
    }

    /// Pins a tab (it leaves its group and joins the end of the pinned block) or unpins it (it stays just under the block).
    pub fn setPinned(self: *Window, id: Id, pinned: bool) !void {
        const loc = self.locate(id) orelse return error.NoSuchTab;
        if (self.tabAt(loc).pinned == pinned) return;
        if (pinned) {
            const ex = self.extract(id).?;
            var t = ex.tab;
            t.pinned = true;
            self.items.insert(self.gpa, self.pinnedCount(), .{ .tab = t }) catch |e| {
                self.items.append(self.gpa, .{ .tab = t }) catch {};
                return e;
            };
        } else self.tabAt(loc).pinned = false;
        self.normalizePins();
        if (self.active == id) self.select(id);
    }

    /// The pinned-block invariant: pinned tabs are top-level and first, in their old order; a pinned tab found in a group
    /// (a restored file edited by hand) loses its pin.
    pub fn normalizePins(self: *Window) void {
        for (self.items.items) |*it| if (it.* == .group) for (it.group.tabs.items) |*t| {
            t.pinned = false;
        };
        var front: usize = 0;
        for (self.items.items, 0..) |it, i| if (it == .tab and it.tab.pinned) {
            std.mem.rotate(Item, self.items.items[front .. i + 1], i - front);
            front += 1;
        };
    }

    /// Moves a tab so that it ends at position `index` among all tabs (0-based, clamped to the last).
    pub fn moveToFlat(self: *Window, id: Id, index: usize) !void {
        const from = self.flatIndex(id) orelse return error.NoSuchTab;
        const to = @min(index, self.tabCount() - 1);
        if (to == from) return;
        const loc = self.locate(self.tabAtFlat(to).?).?;
        const k: usize = if (to > from) 1 else 0;
        if (loc.sub) |j| return self.moveTab(id, .{ .group = .{ .id = self.items.items[loc.item].group.id, .index = j + k } });
        return self.moveTab(id, .{ .top = loc.item + k });
    }

    /// Moves a whole group to a gap in the item list (G6).
    pub fn moveGroup(self: *Window, gid: Id, gap: usize) !void {
        const gi = self.groupIndex(gid) orelse return;
        const it = self.items.orderedRemove(gi);
        const at = @min(if (gi < gap) gap - 1 else gap, self.items.items.len);
        try self.items.insert(self.gpa, at, it);
        self.normalizePins();
    }

    pub fn firstUnusedColor(self: *const Window) u8 {
        var used: [color_count]bool = @splat(false);
        var n: usize = 0;
        for (self.items.items) |it| if (it == .group) {
            used[it.group.color % color_count] = true;
            n += 1;
        };
        for (used, 0..) |u, i| if (!u) return @intCast(i);
        return @intCast(n % color_count);
    }

    fn newGroupAt(self: *Window, at: usize, name: []const u8) !Id {
        const nm = try self.gpa.dupe(u8, name);
        errdefer self.gpa.free(nm);
        const gid = self.newId();
        try self.items.insert(self.gpa, @min(at, self.items.items.len), .{ .group = .{ .id = gid, .name = nm, .color = self.firstUnusedColor() } });
        return gid;
    }

    /// A tab dropped on another tab and held (T11). Joins the target's group, or makes a new
    /// group holding the target and then the dragged tab. Returns the group id.
    pub fn groupOnto(self: *Window, dragged: Id, target: Id) !Id {
        if (dragged == target) return error.SameTab;
        if (self.tab(dragged)) |d| if (d.pinned) return error.Pinned;
        if (self.tab(target)) |d| if (d.pinned) return error.Pinned;
        const tl = self.locate(target) orelse return error.NoSuchTab;
        if (self.locate(dragged) == null) return error.NoSuchTab;
        if (tl.sub != null) {
            const gid = self.items.items[tl.item].group.id;
            const idx = tl.sub.?;
            try self.moveTab(dragged, .{ .group = .{ .id = gid, .index = idx + 1 } });
            return gid;
        }
        const ex = self.extract(dragged).?;
        errdefer self.items.append(self.gpa, .{ .tab = ex.tab }) catch {};
        const at = self.locate(target).?.item;
        const gid = try self.newGroupAt(at, "Group");
        // newGroupAt put the group before the target, which is now one item later.
        const g = self.group(gid).?;
        const target_item = self.items.orderedRemove(at + 1);
        try g.tabs.append(self.gpa, target_item.tab);
        try g.tabs.append(self.gpa, ex.tab);
        return gid;
    }

    /// New group around one tab, at that tab's place (the "New Group" menu item).
    pub fn groupTab(self: *Window, id: Id) !Id {
        const loc = self.locate(id) orelse return error.NoSuchTab;
        if (loc.sub != null) return self.items.items[loc.item].group.id;
        if (self.tabAt(loc).pinned) return error.Pinned;
        const gid = try self.newGroupAt(loc.item, "Group");
        const g = self.group(gid).?;
        const moved = self.items.orderedRemove(loc.item + 1);
        try g.tabs.append(self.gpa, moved.tab);
        return gid;
    }

    pub fn ungroup(self: *Window, gid: Id) !void {
        const gi = self.groupIndex(gid) orelse return;
        var g = self.items.orderedRemove(gi).group;
        defer {
            g.tabs.deinit(self.gpa);
            self.gpa.free(g.name);
            if (g.icon) |s| self.gpa.free(s);
        }
        for (g.tabs.items, 0..) |t, k| try self.items.insert(self.gpa, gi + k, .{ .tab = t });
    }

    /// A tab leaves its group and lands just past the group's end.
    pub fn removeFromGroup(self: *Window, id: Id) !void {
        const gid = self.groupOf(id) orelse return;
        const gi = self.groupIndex(gid).?;
        try self.moveTab(id, .{ .top = gi + 1 });
        if (self.active == id) self.select(id);
    }

    pub fn setFolded(self: *Window, gid: Id, folded: bool) void {
        if (self.group(gid)) |g| g.folded = folded;
    }

    pub fn renameGroup(self: *Window, gid: Id, name: []const u8) !void {
        const g = self.group(gid) orelse return;
        if (name.len == 0) return;
        const fresh = try self.gpa.dupe(u8, name);
        self.gpa.free(g.name);
        g.name = fresh;
    }

    pub fn setGroupColor(self: *Window, gid: Id, color: u8) void {
        if (self.group(gid)) |g| g.color = color % color_count;
    }

    pub fn setGroupIcon(self: *Window, gid: Id, icon: ?[]const u8) !void {
        const g = self.group(gid) orelse return;
        const fresh: ?[]u8 = if (icon) |s| (if (s.len == 0) null else try self.gpa.dupe(u8, s)) else null;
        if (g.icon) |old| self.gpa.free(old);
        g.icon = fresh;
    }

    pub fn groupTabIds(self: *const Window, gid: Id, out: *std.ArrayList(Id)) !void {
        const g = self.group(gid) orelse return;
        for (g.tabs.items) |t| try out.append(self.gpa, t.id);
    }

    // Rows and drops

    /// The visible rows, top to bottom. A folded group shows its header and its active tab (G3).
    pub fn rows(self: *const Window, out: *std.ArrayList(Row)) !void {
        for (self.items.items) |it| switch (it) {
            .tab => |t| try out.append(self.gpa, .{ .tab = t.id }),
            .group => |g| {
                try out.append(self.gpa, .{ .header = g.id });
                for (g.tabs.items) |t| if (!g.folded or t.id == self.active) try out.append(self.gpa, .{ .tab = t.id });
            },
        };
    }

    /// True when `needle` fuzzy-matches the tab's title or its folder's name (type to find in the sidebar).
    pub fn tabMatches(self: *const Window, id: Id, needle: []const u8) bool {
        if (needle.len == 0) return true;
        if (fileindex.fuzzy(needle, self.displayTitle(id)) != null) return true;
        const cwd = self.activeCwd(id) orelse return false;
        return fileindex.fuzzy(needle, std.fs.path.basename(cwd)) != null;
    }

    /// The rows left by a type-to-find query: every matching tab, folded groups included, and the header of a group that
    /// has a match. An empty query gives `rows`.
    pub fn rowsMatching(self: *const Window, out: *std.ArrayList(Row), needle: []const u8) !void {
        if (needle.len == 0) return self.rows(out);
        for (self.items.items) |it| switch (it) {
            .tab => |t| if (self.tabMatches(t.id, needle)) try out.append(self.gpa, .{ .tab = t.id }),
            .group => |g| {
                var any = false;
                for (g.tabs.items) |t| if (self.tabMatches(t.id, needle)) {
                    if (!any) try out.append(self.gpa, .{ .header = g.id });
                    any = true;
                    try out.append(self.gpa, .{ .tab = t.id });
                };
            },
        };
    }

    /// Where a tab dropped before or after visible row `row` lands. `row == rs.len` means the empty
    /// space under the last row, which is the end of the list.
    pub fn dropPlace(self: *const Window, rs: []const Row, row: usize, after: bool) Place {
        if (row >= rs.len) return .{ .top = self.items.items.len };
        switch (rs[row]) {
            .header => |gid| {
                const gi = self.groupIndex(gid).?;
                if (!after) return .{ .top = gi };
                return if (self.items.items[gi].group.folded) .{ .top = gi + 1 } else .{ .group = .{ .id = gid, .index = 0 } };
            },
            .tab => |id| {
                const loc = self.locate(id).?;
                const k: usize = if (after) 1 else 0;
                if (loc.sub) |j| return .{ .group = .{ .id = self.items.items[loc.item].group.id, .index = j + k } };
                return .{ .top = loc.item + k };
            },
        }
    }

    /// The gap in the item list for a whole-group drag onto visible row `row`.
    pub fn groupGap(self: *const Window, rs: []const Row, row: usize, after: bool) usize {
        if (row >= rs.len) return self.items.items.len;
        const item = switch (rs[row]) {
            .header => |gid| self.groupIndex(gid).?,
            .tab => |id| self.locate(id).?.item,
        };
        return if (after) item + 1 else item;
    }

    // Keys

    fn visibleTabs(self: *const Window, out: *std.ArrayList(Id)) !void {
        var rs: std.ArrayList(Row) = .empty;
        defer rs.deinit(self.gpa);
        try self.rows(&rs);
        for (rs.items) |r| if (r == .tab) try out.append(self.gpa, r.tab);
    }

    /// Next (1) or previous (-1) visible tab, wrapping. Folded groups are skipped (T8).
    pub fn cycle(self: *const Window, step: i32) !?Id {
        var v: std.ArrayList(Id) = .empty;
        defer v.deinit(self.gpa);
        try self.visibleTabs(&v);
        if (v.items.len == 0) return null;
        const i = std.mem.indexOfScalar(Id, v.items, self.active) orelse 0;
        const n: i64 = @intCast(v.items.len);
        return v.items[@intCast(@mod(@as(i64, @intCast(i)) + step, n))];
    }

    /// Number keys address visible rows, top to bottom. 1 to 8 are positions, 9 is the last tab.
    pub fn gotoNumber(self: *const Window, n: u8) !?Id {
        var v: std.ArrayList(Id) = .empty;
        defer v.deinit(self.gpa);
        try self.visibleTabs(&v);
        if (v.items.len == 0 or n == 0) return null;
        if (n == 9) return v.items[v.items.len - 1];
        return if (n <= v.items.len) v.items[n - 1] else null;
    }

    fn rowContainer(self: *const Window, r: Row) Id {
        return switch (r) {
            .header => |g| g,
            .tab => |id| self.groupOf(id) orelse 0,
        };
    }

    /// One step down (1) or up (-1) the visible rows (T9). A tab leaves its group at the group's
    /// edge, and passes a whole group in one step.
    pub fn moveBy(self: *Window, id: Id, step: i32) !void {
        var rs: std.ArrayList(Row) = .empty;
        defer rs.deinit(self.gpa);
        try self.rows(&rs);
        var r: usize = 0;
        while (r < rs.items.len) : (r += 1) if (rs.items[r] == .tab and rs.items[r].tab == id) break;
        if (r == rs.items.len) return;
        const mine = self.groupOf(id) orelse 0;
        if (step > 0) {
            if (r + 1 >= rs.items.len) return;
            const next = rs.items[r + 1];
            const cn = self.rowContainer(next);
            if (cn == mine and (mine != 0 or next == .tab)) return self.moveTab(id, self.dropPlace(rs.items, r + 1, true));
            const target = if (mine != 0 and cn != mine) mine else cn;
            return self.moveTab(id, .{ .top = self.groupIndex(target).? + 1 });
        }
        if (r == 0) return;
        const prev = rs.items[r - 1];
        const cp = self.rowContainer(prev);
        if (cp == mine and (mine != 0 and prev == .tab or mine == 0 and prev == .tab)) return self.moveTab(id, self.dropPlace(rs.items, r - 1, false));
        const target = if (mine != 0) mine else cp;
        if (target == 0) return self.moveTab(id, self.dropPlace(rs.items, r - 1, false));
        return self.moveTab(id, .{ .top = self.groupIndex(target).? });
    }

    // Panes

    pub fn splitPane(self: *Window, tab_id: Id, target: Id, dir: Dir, cwd: ?[]const u8) !Id {
        return self.splitPaneAt(tab_id, target, dir, cwd, false);
    }

    /// With `before` the new pane takes the left or upper half.
    pub fn splitPaneAt(self: *Window, tab_id: Id, target: Id, dir: Dir, cwd: ?[]const u8, before: bool) !Id {
        const t = self.tab(tab_id) orelse return error.NoSuchTab;
        const dup: ?[]u8 = if (cwd) |s| try self.gpa.dupe(u8, s) else null;
        errdefer if (dup) |d| self.gpa.free(d);
        const pid = self.newId();
        _ = try t.panes.splitAt(target, dir, .{ .id = pid, .cwd = dup }, before);
        t.active_pane = pid;
        return pid;
    }

    /// Closes a pane; the tab goes with its last pane. On a board the only tile of a section becomes a slot first.
    pub fn closePane(self: *Window, pane_id: Id, remember: bool) !CloseResult {
        const tid = self.tabOfPane(pane_id) orelse return .{ .tab_closed = false, .window_empty = self.items.items.len == 0 };
        const t = self.tab(tid).?;
        if (t.isBoard()) {
            const next = try t.panes.neighbor(pane_id, 1);
            switch (t.panes.closeLeaf(pane_id)) {
                .last => return self.closeTab(tid, remember),
                .removed => {
                    if (t.active_pane == pane_id) t.active_pane = next;
                },
                .slotted, .missing => {},
            }
            return .{ .tab_closed = false, .window_empty = false };
        }
        if (t.panes.count() == 1) return self.closeTab(tid, remember);
        const next = try t.panes.neighbor(pane_id, 1);
        _ = t.panes.remove(pane_id);
        if (t.active_pane == pane_id) t.active_pane = next;
        return .{ .tab_closed = false, .window_empty = false };
    }

    // Restore

    pub fn adoptTab(self: *Window, group_id: ?Id, t: Tab) !void {
        if (group_id) |gid| {
            const g = self.group(gid) orelse return error.NoSuchGroup;
            var member = t;
            member.pinned = false;
            try g.tabs.append(self.gpa, member);
        } else try self.items.append(self.gpa, .{ .tab = t });
    }

    pub fn adoptGroup(self: *Window, name: []const u8, color: u8, icon: ?[]const u8, folded: bool) !Id {
        const nm = try self.gpa.dupe(u8, name);
        errdefer self.gpa.free(nm);
        const ic: ?[]u8 = if (icon) |s| try self.gpa.dupe(u8, s) else null;
        const gid = self.newId();
        try self.items.append(self.gpa, .{ .group = .{ .id = gid, .name = nm, .color = color % color_count, .icon = ic, .folded = folded } });
        return gid;
    }

    pub fn emptyTab(self: *Window, pane_cwd: ?[]const u8) !Tab {
        return self.makeTab(pane_cwd);
    }

    /// Test and debug aid: every invariant the model promises.
    pub fn check(self: *const Window) !void {
        var seen: std.AutoHashMap(Id, void) = .init(self.gpa);
        defer seen.deinit();
        var tabs: usize = 0;
        for (self.items.items) |it| switch (it) {
            .tab => |t| {
                try std.testing.expect(!(try seen.fetchPut(t.id, {}) != null));
                tabs += 1;
            },
            .group => |g| {
                try std.testing.expect(g.tabs.items.len > 0);
                for (g.tabs.items) |t| {
                    try std.testing.expect(!(try seen.fetchPut(t.id, {}) != null));
                    tabs += 1;
                }
            },
        };
        try std.testing.expectEqual(tabs, self.tabCount());
        if (tabs == 0) try std.testing.expectEqual(@as(Id, 0), self.active) else try std.testing.expect(self.locate(self.active) != null);
    }
};

/// The `depth`-th folder of a file's path counting from the file up (0 is its own folder).
fn folderFromEnd(path: []const u8, depth: usize) ?[]const u8 {
    var it = std.mem.splitBackwardsScalar(u8, std.fs.path.dirname(path) orelse return null, '/');
    var k: usize = 0;
    while (it.next()) |c| {
        if (c.len == 0) continue;
        if (k == depth) return c;
        k += 1;
    }
    return null;
}

fn parentLabel(buf: []u8, mine: []const u8, others: []const []const u8) ?[]const u8 {
    if (others.len == 0) return null;
    var depth: usize = 0;
    while (folderFromEnd(mine, depth)) |folder| : (depth += 1) {
        var unique = true;
        for (others) |o| {
            if (folderFromEnd(o, depth)) |f| if (std.mem.eql(u8, f, folder)) {
                unique = false;
                break;
            };
        }
        if (unique) return if (depth == 0) folder else std.fmt.bufPrint(buf, "…/{s}", .{folder}) catch folder;
    }
    return folderFromEnd(mine, 0);
}

test "duplicate file names show the folder that tells them apart" {
    var buf: [64]u8 = undefined;
    try std.testing.expect(parentLabel(&buf, "/a/x/main.zig", &.{}) == null);
    try std.testing.expectEqualStrings("x", parentLabel(&buf, "/a/x/main.zig", &.{"/a/y/main.zig"}).?);
    // The nearest folders are shared: the first folder up that differs, with an ellipsis.
    try std.testing.expectEqualStrings("…/x", parentLabel(&buf, "/a/x/src/main.zig", &.{"/a/y/src/main.zig"}).?);
}

fn freeTab(gpa: std.mem.Allocator, t: *Tab) void {
    if (t.user_title) |s| gpa.free(s);
    if (t.icon) |s| gpa.free(s);
    t.panes.deinit();
}

fn freeShell(gpa: std.mem.Allocator, sh: *Shell) void {
    if (sh.pane.cwd) |s| gpa.free(s);
    if (sh.pane.title) |s| gpa.free(s);
    if (sh.name) |s| gpa.free(s);
}

fn freeGroup(gpa: std.mem.Allocator, g: *Group) void {
    for (g.tabs.items) |*t| freeTab(gpa, t);
    g.tabs.deinit(gpa);
    gpa.free(g.name);
    if (g.icon) |s| gpa.free(s);
}

fn freeClosed(gpa: std.mem.Allocator, c: *Closed) void {
    if (c.user_title) |s| gpa.free(s);
    if (c.icon) |s| gpa.free(s);
    if (c.cwd) |s| gpa.free(s);
    if (c.path) |s| gpa.free(s);
    if (c.board) |*b| b.deinit();
}

// Tests

const t_alloc = std.testing.allocator;

fn ids(w: *const Window, buf: []Id) []Id {
    var n: usize = 0;
    for (w.items.items) |it| switch (it) {
        .tab => |t| {
            buf[n] = t.id;
            n += 1;
        },
        .group => |g| for (g.tabs.items) |t| {
            buf[n] = t.id;
            n += 1;
        },
    };
    return buf[0..n];
}

fn makeTabs(w: *Window, n: usize) ![8]Id {
    var out: [8]Id = @splat(0);
    for (0..n) |i| out[i] = (try w.newTab(.{})).tab;
    return out;
}

test "new tabs append and become active" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    try std.testing.expectEqual(t[2], w.active);
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, t[0..3], ids(&w, &buf));
    try w.check();
}

test "move a top-level tab, indices count the list before the move" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    try w.moveTab(t[0], .{ .top = 3 }); // before t[3]
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ t[1], t[2], t[0], t[3] }, ids(&w, &buf));
    try w.moveTab(t[3], .{ .top = 0 });
    try std.testing.expectEqualSlices(Id, &.{ t[3], t[1], t[2], t[0] }, ids(&w, &buf));
    try w.check();
}

test "group two tabs by dwell, join, and move in and out" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    const g = try w.groupOnto(t[2], t[0]); // new group [t0, t2]
    try std.testing.expectEqual(@as(usize, 3), w.items.items.len);
    try std.testing.expectEqual(@as(usize, 2), w.group(g).?.tabs.items.len);
    try std.testing.expectEqual(g, w.groupOf(t[2]).?);
    const g2 = try w.groupOnto(t[3], t[2]); // joins the target's group
    try std.testing.expectEqual(g, g2);
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ t[0], t[2], t[3], t[1] }, ids(&w, &buf));
    try w.moveTab(t[1], .{ .group = .{ .id = g, .index = 1 } });
    try std.testing.expectEqualSlices(Id, &.{ t[0], t[1], t[2], t[3] }, ids(&w, &buf));
    try std.testing.expectEqual(g, w.groupOf(t[1]).?);
    try w.removeFromGroup(t[3]);
    try std.testing.expect(w.groupOf(t[3]) == null);
    try std.testing.expectEqual(@as(usize, 2), w.items.items.len); // group, then t3
    try w.check();
}

test "a group can never be empty or split" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    const g = try w.groupOnto(t[1], t[0]);
    try w.moveTab(t[0], .{ .top = 3 }); // out of the group
    try w.check();
    try w.moveTab(t[1], .{ .top = 0 }); // the last member leaves: the group disappears
    try std.testing.expect(w.group(g) == null);
    try w.check();
    // Dropping the lone member into its own group leaves everything as it was.
    const g2 = try w.groupTab(t[2]);
    try w.moveTab(t[2], .{ .group = .{ .id = g2, .index = 0 } });
    try std.testing.expect(w.group(g2) == null);
    try w.check();
}

test "ungroup keeps the tabs in place" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    const g = try w.groupOnto(t[1], t[0]);
    try w.ungroup(g);
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, t[0..3], ids(&w, &buf));
    try std.testing.expectEqual(@as(usize, 3), w.items.items.len);
    try w.check();
}

test "close the active tab selects the right neighbor, then the last" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    w.select(t[1]);
    _ = try w.closeTab(t[1], true);
    try std.testing.expectEqual(t[2], w.active);
    w.select(t[3]);
    _ = try w.closeTab(t[3], true);
    try std.testing.expectEqual(t[2], w.active);
    try w.check();
}

test "close the last tab empties the window" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 1);
    const r = try w.closeTab(t[0], false);
    try std.testing.expect(r.window_empty);
    try std.testing.expectEqual(@as(Id, 0), w.active);
    try w.check();
}

test "reopen restores cwd, rename and place; an exited shell is not remembered" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    try w.setPaneCwd((w.tab(t[1]).?).active_pane, "/tmp/build");
    try w.setUserTitle(t[1], "build");
    _ = try w.closeTab(t[1], true);
    _ = try w.closeTab(t[2], false);
    const r = (try w.reopen()).?;
    try std.testing.expect(try w.reopen() == null);
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ t[0], r.tab }, ids(&w, &buf));
    try std.testing.expectEqualStrings("build", w.displayTitle(r.tab));
    try std.testing.expectEqualStrings("/tmp/build", w.activeCwd(r.tab).?);
    try std.testing.expectEqual(r.tab, w.active);
    try w.check();
}

test "reopen puts a grouped tab back into its group" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    const g = try w.groupOnto(t[1], t[0]);
    _ = try w.closeTab(t[0], true);
    const r = (try w.reopen()).?;
    try std.testing.expectEqual(g, w.groupOf(r.tab).?);
    try std.testing.expectEqual(@as(usize, 0), blk: {
        for (w.group(g).?.tabs.items, 0..) |x, i| if (x.id == r.tab) break :blk i;
        break :blk 99;
    });
    try w.check();
}

test "rename beats the shell title, and clearing it brings the shell title back" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 1);
    const p = w.tab(t[0]).?.active_pane;
    try std.testing.expectEqualStrings("Terminal", w.displayTitle(t[0]));
    try w.setPaneTitle(p, "~");
    try std.testing.expectEqualStrings("~", w.displayTitle(t[0]));
    try w.setUserTitle(t[0], "build");
    try w.setPaneTitle(p, "vim README");
    try std.testing.expectEqualStrings("build", w.displayTitle(t[0]));
    try w.setUserTitle(t[0], "");
    try std.testing.expectEqualStrings("vim README", w.displayTitle(t[0]));
}

test "fold: header plus the active tab stay, selecting a hidden tab unfolds" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    const g = try w.groupOnto(t[1], t[0]);
    try w.moveTab(t[2], .{ .group = .{ .id = g, .index = 2 } });
    w.select(t[1]);
    w.setFolded(g, true);
    var rs: std.ArrayList(Row) = .empty;
    defer rs.deinit(t_alloc);
    try w.rows(&rs);
    try std.testing.expectEqual(@as(usize, 3), rs.items.len); // header, t1 and the loose t3
    try std.testing.expectEqual(t[1], rs.items[1].tab);
    // Number keys count visible rows: 2 is t1, 3 is the tab after the group.
    try std.testing.expectEqual(t[1], (try w.gotoNumber(1)).?);
    try std.testing.expectEqual(t[3], (try w.gotoNumber(2)).?);
    w.select(t[0]);
    try std.testing.expect(!w.group(g).?.folded);
    try w.check();
}

test "cycle wraps and skips hidden tabs" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    const g = try w.groupOnto(t[1], t[0]);
    w.select(t[0]);
    w.setFolded(g, true);
    try std.testing.expectEqual(t[2], (try w.cycle(1)).?);
    w.select(t[2]); // the folded group now shows no tab at all
    try std.testing.expectEqual(t[2], (try w.cycle(1)).?);
    w.setFolded(g, false);
    try std.testing.expectEqual(t[0], (try w.cycle(1)).?);
    try std.testing.expectEqual(t[1], (try w.cycle(-1)).?);
    try std.testing.expectEqual(t[2], (try w.gotoNumber(9)).?);
}

test "drop places come from row arithmetic" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    const g = try w.groupOnto(t[1], t[0]); // rows: header, t0, t1, t2, t3
    var rs: std.ArrayList(Row) = .empty;
    defer rs.deinit(t_alloc);
    try w.rows(&rs);
    try std.testing.expectEqual(@as(usize, 5), rs.items.len);
    try std.testing.expectEqual(Place{ .top = 0 }, w.dropPlace(rs.items, 0, false));
    try std.testing.expectEqual(Place{ .group = .{ .id = g, .index = 0 } }, w.dropPlace(rs.items, 0, true));
    try std.testing.expectEqual(Place{ .group = .{ .id = g, .index = 1 } }, w.dropPlace(rs.items, 2, false));
    try std.testing.expectEqual(Place{ .group = .{ .id = g, .index = 2 } }, w.dropPlace(rs.items, 2, true));
    try std.testing.expectEqual(Place{ .top = 1 }, w.dropPlace(rs.items, 3, false));
    try std.testing.expectEqual(Place{ .top = 3 }, w.dropPlace(rs.items, 4, true));
    try std.testing.expectEqual(Place{ .top = 3 }, w.dropPlace(rs.items, 5, false));
    try std.testing.expectEqual(@as(usize, 2), w.groupGap(rs.items, 3, true));
}

test "a whole group moves as one unit" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    const g = try w.groupOnto(t[1], t[0]);
    try w.moveGroup(g, 3); // after t2, before nothing: gap 3 is the end
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ t[2], t[3], t[0], t[1] }, ids(&w, &buf));
    try w.moveGroup(g, 0);
    try std.testing.expectEqualSlices(Id, &.{ t[0], t[1], t[2], t[3] }, ids(&w, &buf));
    try w.check();
}

test "move by one row passes a group in one step and leaves it at its edge" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    const g = try w.groupOnto(t[2], t[1]); // t0, [t1, t2], t3
    try w.moveBy(t[0], 1);
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ t[1], t[2], t[0], t[3] }, ids(&w, &buf));
    try std.testing.expect(w.groupOf(t[0]) == null);
    try w.moveBy(t[2], 1); // last member steps out
    try std.testing.expect(w.groupOf(t[2]) == null);
    try w.moveBy(t[3], -1);
    try w.check();
    _ = g;
}

test "activity badge only on background tabs and clears on select" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 2);
    const p0 = w.tab(t[0]).?.active_pane;
    const p1 = w.tab(t[1]).?.active_pane;
    try std.testing.expect(w.noteActivity(p0));
    try std.testing.expect(w.tab(t[0]).?.badge);
    try std.testing.expect(!w.noteActivity(p1)); // active tab
    w.select(t[0]);
    try std.testing.expect(!w.tab(t[0]).?.badge);
}

test "panes: split, close one, close the last pane closes the tab" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 2);
    const p0 = w.tab(t[0]).?.active_pane;
    const p1 = try w.splitPane(t[0], p0, .horizontal, "/tmp");
    try std.testing.expectEqual(@as(usize, 2), w.tab(t[0]).?.panes.count());
    try std.testing.expectEqual(p1, w.tab(t[0]).?.active_pane);
    var r = try w.closePane(p1, true);
    try std.testing.expect(!r.tab_closed);
    try std.testing.expectEqual(p0, w.tab(t[0]).?.active_pane);
    r = try w.closePane(p0, true);
    try std.testing.expect(r.tab_closed);
    try w.check();
}

test "tab-title modes" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 1);
    const p = w.tab(t[0]).?.active_pane;
    try w.setPaneTitle(p, "vim README");
    try w.setPaneCwd(p, "/tmp/work");
    defer title_mode = .terminal;
    title_mode = .terminal;
    try std.testing.expectEqualStrings("vim README", w.displayTitle(t[0]));
    title_mode = .cwd;
    try std.testing.expectEqualStrings("work", w.displayTitle(t[0]));
    title_mode = .command;
    try std.testing.expectEqualStrings("vim README", w.displayTitle(t[0]));
    try w.setUserTitle(t[0], "build");
    title_mode = .cwd;
    try std.testing.expectEqualStrings("build", w.displayTitle(t[0]));
}

test "ids are unique across windows" {
    var a = Window.init(t_alloc);
    defer a.deinit();
    var b = Window.init(t_alloc);
    defer b.deinit();
    const ta = try a.newTab(.{});
    const tb = try b.newTab(.{});
    try std.testing.expect(ta.tab != tb.tab and ta.pane != tb.pane and ta.tab != tb.pane);
}

test "a tab made without focus leaves the active tab alone, the first tab is always active" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const first = try w.newTab(.{ .focus = false });
    try std.testing.expectEqual(first.tab, w.active);
    const second = try w.newTab(.{ .focus = false });
    try std.testing.expectEqual(first.tab, w.active);
    try std.testing.expectEqual(@as(?usize, 1), w.flatIndex(second.tab));
    _ = try w.newTab(.{});
    try std.testing.expect(w.active != first.tab);
    try w.check();
}

test "panel shells: add, rename, title, close, hide when empty" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    _ = try w.newTab(.{});
    try std.testing.expect(!w.panel.visible);
    const a = try w.newShell("/tmp/work");
    const b = try w.newShell(null);
    try std.testing.expect(w.panel.visible);
    try std.testing.expectEqual(b, w.panel.active);
    try std.testing.expectEqualStrings("work", w.shellTitle(a));
    try std.testing.expectEqualStrings("Terminal", w.shellTitle(b));
    try w.setPaneTitle(a, "htop"); // paneRef reaches panel shells
    try std.testing.expectEqualStrings("htop", w.shellTitle(a));
    try w.renameShell(a, "monitor");
    try std.testing.expectEqualStrings("monitor", w.shellTitle(a));
    try w.renameShell(a, "");
    try std.testing.expectEqualStrings("htop", w.shellTitle(a));
    // A shell is not a tab pane.
    try std.testing.expect(w.tabOfPane(a) == null);
    try std.testing.expect(w.closeShell(b));
    try std.testing.expectEqual(a, w.panel.active);
    try std.testing.expect(!w.closeShell(b));
    try std.testing.expect(w.closeShell(a));
    try std.testing.expect(!w.panel.visible);
    try std.testing.expectEqual(@as(Id, 0), w.panel.active);
    try w.check();
}

test "folder is kept and replaced" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    try w.setFolder("/tmp/a");
    try w.setFolder("/tmp/b");
    try std.testing.expectEqualStrings("/tmp/b", w.folder.?);
    try w.setFolder(null);
    try std.testing.expect(w.folder == null);
}

test "a file opens in a tab, a second open selects it, a single click previews and the next preview replaces it" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const term = try w.newTab(.{});
    const a = try w.openFile("/p/a.txt", false, .{});
    try std.testing.expect(a.fresh);
    try std.testing.expectEqual(a.tab, w.active);
    try std.testing.expectEqualStrings("a.txt", w.displayTitle(a.tab));
    try std.testing.expect(w.paneRef(a.pane).?.preview);
    // a preview is replaced in place by the next preview: same tab, new path
    const b = try w.openFile("/p/b.txt", false, .{});
    try std.testing.expectEqual(a.tab, b.tab);
    try std.testing.expectEqualStrings("b.txt", w.displayTitle(a.tab));
    try std.testing.expectEqual(@as(usize, 2), w.tabCount());
    // keeping it (double click) stops the replacing
    _ = try w.openFile("/p/b.txt", true, .{});
    try std.testing.expect(!w.paneRef(a.pane).?.preview);
    const c = try w.openFile("/p/c.txt", false, .{});
    try std.testing.expect(c.tab != a.tab);
    try std.testing.expectEqual(@as(usize, 3), w.tabCount());
    // an open file is selected, not opened twice
    w.select(term.tab);
    const again = try w.openFile("/p/b.txt", false, .{});
    try std.testing.expect(!again.fresh);
    try std.testing.expectEqual(a.tab, w.active);
    try w.check();
}

test "a preview with edits is not replaced, and a dirty file is listed" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const a = try w.openFile("/p/a.txt", false, .{});
    w.setDirty(a.pane, true);
    try std.testing.expect(!w.paneRef(a.pane).?.preview); // the first edit keeps the tab
    const b = try w.openFile("/p/b.txt", false, .{});
    try std.testing.expect(a.tab != b.tab);
    var dirty: std.ArrayList(Id) = .empty;
    defer dirty.deinit(t_alloc);
    try w.dirtyPanes(&dirty);
    try std.testing.expectEqualSlices(Id, &.{a.pane}, dirty.items);
    try std.testing.expect(w.hasUnsaved());
    w.setDirty(a.pane, false);
    dirty.clearRetainingCapacity();
    try w.dirtyPanes(&dirty);
    try std.testing.expectEqual(@as(usize, 0), dirty.items.len);
}

test "a closed file tab comes back as the same file; a new tab from a file starts in its folder" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    _ = try w.newTab(.{});
    const a = try w.openFile("/p/dir/a.txt", true, .{});
    try std.testing.expectEqualStrings("/p/dir", w.activeCwd(a.tab).?);
    _ = try w.closeTab(a.tab, true);
    const r = (try w.reopen()).?;
    try std.testing.expectEqual(Kind_file, w.paneRef(r.pane).?.kind);
    try std.testing.expectEqualStrings("/p/dir/a.txt", w.paneRef(r.pane).?.path.?);
}

const Kind_file = panes.Kind.file;

test "a board holds sections; closing tiles and sections follows the board rules" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const b = try w.newBoard(.{});
    try std.testing.expect(w.tab(b.tab).?.isBoard());
    try std.testing.expectEqualStrings("Board", w.displayTitle(b.tab));
    try std.testing.expectEqual(Tab.kind(w.tab(b.tab).?), .board);
    var sids: std.ArrayList(Id) = .empty;
    defer sids.deinit(t_alloc);
    try w.tab(b.tab).?.panes.sectionIds(&sids);
    const first = sids.items[0];
    const second = try w.addSection(b.tab, first, .horizontal, false);
    try w.renameSection(b.tab, second, "Build");
    try std.testing.expectEqualStrings("Build", w.tab(b.tab).?.panes.findSection(second).?.name);
    try w.setSwatch(b.tab, second, 9); // clamped
    try std.testing.expectEqual(@as(u8, 5), w.tab(b.tab).?.panes.findSection(second).?.swatch);
    // a slot takes a shell
    try w.fillSlot(b.tab, b.pane, .terminal, "/tmp", null);
    try std.testing.expectEqual(panes.Kind.terminal, w.paneRef(b.pane).?.kind);
    try std.testing.expectError(error.NotASlot, w.fillSlot(b.tab, b.pane, .terminal, null, null));
    // closing the shell leaves a slot; the tab stays
    const r = try w.closePane(b.pane, false);
    try std.testing.expect(!r.tab_closed);
    try std.testing.expectEqual(panes.Kind.slot, w.paneRef(b.pane).?.kind);
    // closing the slot takes its section away
    _ = try w.closePane(b.pane, false);
    try std.testing.expectEqual(@as(usize, 1), w.tab(b.tab).?.panes.count());
    try std.testing.expect(!(try w.removeSection(b.tab, second))); // the only section stays
    // closing the last slot closes the tab
    const last = w.tab(b.tab).?.active_pane;
    const done = try w.closePane(last, false);
    try std.testing.expect(done.tab_closed and done.window_empty);
}

test "attach moves a tab's panes into a board and detach moves a tile back out, panes keep their ids" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const term = try w.newTab(.{ .cwd = "/tmp" });
    const b = try w.newBoard(.{});
    var sids: std.ArrayList(Id) = .empty;
    defer sids.deinit(t_alloc);
    try w.tab(b.tab).?.panes.sectionIds(&sids);
    try w.attachTab(term.tab, b.tab, sids.items[0]);
    try std.testing.expectEqual(@as(usize, 1), w.tabCount());
    try std.testing.expectEqual(b.tab, w.active);
    try std.testing.expectEqual(b.tab, w.tabOfPane(term.pane).?);
    try std.testing.expect(w.paneRef(b.pane) == null); // the slot made way
    try std.testing.expectError(error.SameTab, w.attachTab(b.tab, b.tab, sids.items[0]));
    // a second section with a slot, then the shell leaves the board
    _ = try w.addSection(b.tab, sids.items[0], .horizontal, false);
    const out = (try w.detachTile(b.tab, term.pane)).?;
    try std.testing.expectEqual(term.pane, out.pane);
    try std.testing.expectEqual(@as(usize, 2), w.tabCount());
    try std.testing.expectEqual(out.tab, w.tabOfPane(term.pane).?);
    try std.testing.expectEqual(out.tab, w.active);
    // the board is left with its slots only; its first section keeps a slot
    try std.testing.expectEqual(@as(usize, 2), w.tab(b.tab).?.panes.count());
    try w.check();
}

test "a board does not go onto a board and a plain tab is not a board" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const a = try w.newBoard(.{});
    const b = try w.newBoard(.{});
    var sids: std.ArrayList(Id) = .empty;
    defer sids.deinit(t_alloc);
    try w.tab(a.tab).?.panes.sectionIds(&sids);
    try std.testing.expectError(error.NotABoard, w.attachTab(b.tab, a.tab, sids.items[0]));
    const t = try w.newTab(.{});
    try std.testing.expectError(error.NotABoard, w.addSection(t.tab, 1, .horizontal, false));
}

test "a renamed folder moves the file panes under it" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const a = try w.openFile("/p/dir/a.txt", true, .{});
    const b = try w.openFile("/p/dir2/b.txt", true, .{});
    const c = try w.openFile("/p/dir", true, .{}); // a path equal to the old one
    try w.pathMoved("/p/dir", "/p/new");
    try std.testing.expectEqualStrings("/p/new/a.txt", w.paneRef(a.pane).?.path.?);
    try std.testing.expectEqualStrings("/p/dir2/b.txt", w.paneRef(b.pane).?.path.?); // a longer name is not under it
    try std.testing.expectEqualStrings("/p/new", w.paneRef(c.pane).?.path.?);
}

test "a tile moved by its header lands beside, swaps, goes to a new section, and undo puts it back" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const b = try w.newBoard(.{});
    try w.fillSlot(b.tab, b.pane, .terminal, "/tmp", null);
    const second = try w.splitTile(b.tab, b.pane, .horizontal);
    try w.fillSlot(b.tab, second, .terminal, "/var", null);
    var leaves: std.ArrayList(Id) = .empty;
    defer leaves.deinit(t_alloc);
    try w.tab(b.tab).?.panes.leaves(&leaves);
    try std.testing.expectEqualSlices(Id, &.{ b.pane, second }, leaves.items);
    // beside the first on its left: the order flips
    try std.testing.expect(try w.moveTile(b.tab, second, .{ .beside = .{ .pane = b.pane, .side = .left } }));
    leaves.clearRetainingCapacity();
    try w.tab(b.tab).?.panes.leaves(&leaves);
    try std.testing.expectEqualSlices(Id, &.{ second, b.pane }, leaves.items);
    try std.testing.expectEqualStrings("/var", w.paneRef(second).?.cwd.?);
    // a swap trades places, panes keep their cwd
    try std.testing.expect(try w.moveTile(b.tab, second, .{ .swap = b.pane }));
    leaves.clearRetainingCapacity();
    try w.tab(b.tab).?.panes.leaves(&leaves);
    try std.testing.expectEqualSlices(Id, &.{ b.pane, second }, leaves.items);
    // a new section at the right edge holds the tile
    try std.testing.expect(try w.moveTile(b.tab, second, .{ .new_section = .right }));
    var sids: std.ArrayList(Id) = .empty;
    defer sids.deinit(t_alloc);
    try w.tab(b.tab).?.panes.sectionIds(&sids);
    try std.testing.expectEqual(@as(usize, 2), sids.items.len);
    try std.testing.expectEqual(sids.items[1], w.tab(b.tab).?.panes.sectionOf(second).?.id);
    // three undos walk back; the fourth finds nothing
    try std.testing.expectEqual(boardhist.Step.undone, try w.boardUndo(b.tab, false));
    try std.testing.expectEqual(@as(usize, 1), (blk: {
        sids.clearRetainingCapacity();
        try w.tab(b.tab).?.panes.sectionIds(&sids);
        break :blk sids.items.len;
    }));
    try std.testing.expectEqual(boardhist.Step.undone, try w.boardUndo(b.tab, true));
    try std.testing.expectEqual(boardhist.Step.undone, try w.boardUndo(b.tab, false));
    try std.testing.expectEqual(boardhist.Step.undone, try w.boardUndo(b.tab, false));
    try std.testing.expectEqual(boardhist.Step.undone, try w.boardUndo(b.tab, false));
    try std.testing.expectEqual(boardhist.Step.nothing, try w.boardUndo(b.tab, false));
    // the last tile of a board does not move
    _ = try w.closePane(second, false);
}

test "a closed board comes back with its sections, folders and files" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    _ = try w.newTab(.{});
    const b = try w.newBoard(.{});
    try w.fillSlot(b.tab, b.pane, .terminal, "/work", null);
    var sids: std.ArrayList(Id) = .empty;
    defer sids.deinit(t_alloc);
    try w.tab(b.tab).?.panes.sectionIds(&sids);
    const second = try w.addSection(b.tab, sids.items[0], .horizontal, false);
    try w.renameSection(b.tab, second, "Review");
    const slot = w.tab(b.tab).?.active_pane;
    try w.fillSlot(b.tab, slot, .file, null, "/tmp/notes.md");
    _ = try w.closeTab(b.tab, true);
    try std.testing.expect(w.tab(b.tab) == null);
    const back = (try w.reopen()).?;
    const t = w.tab(back.tab).?;
    try std.testing.expect(t.isBoard());
    sids.clearRetainingCapacity();
    try t.panes.sectionIds(&sids);
    try std.testing.expectEqual(@as(usize, 2), sids.items.len);
    try std.testing.expectEqualStrings("Review", t.panes.findSection(sids.items[1]).?.name);
    try std.testing.expectEqualStrings("/work", t.panes.find(b.pane).?.cwd.?);
    try std.testing.expectEqualStrings("/tmp/notes.md", t.panes.find(slot).?.path.?);
}

test "pinned tabs form a block at the top and stay there" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 4);
    try w.setPinned(t[2], true);
    try w.setPinned(t[3], true);
    try std.testing.expectEqual(@as(usize, 2), w.pinnedCount());
    var buf: [8]Id = undefined;
    try std.testing.expectEqualSlices(Id, &.{ t[2], t[3], t[0], t[1] }, ids(&w, &buf));
    // An unpinned tab dropped into the block lands under it; a pinned tab dropped low stays in the block.
    try w.moveTab(t[0], .{ .top = 0 });
    try std.testing.expectEqualSlices(Id, &.{ t[2], t[3], t[0], t[1] }, ids(&w, &buf));
    try w.moveTab(t[2], .{ .top = 4 });
    try std.testing.expectEqualSlices(Id, &.{ t[3], t[2], t[0], t[1] }, ids(&w, &buf));
    // A new tab opened after a pinned active tab goes below the block.
    w.select(t[3]);
    const n = try w.newTab(.{ .where = .after_active });
    try std.testing.expectEqual(@as(usize, 2), w.pinnedCount());
    try std.testing.expectEqual(n.tab, ids(&w, &buf)[2]);
    try w.setPinned(t[3], false);
    try std.testing.expectEqual(@as(usize, 1), w.pinnedCount());
    try w.check();
}

test "a pinned tab refuses a group and leaves its group when pinned" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    const g = try w.groupOnto(t[1], t[0]);
    try w.setPinned(t[1], true);
    try std.testing.expectEqual(@as(?Id, null), w.groupOf(t[1]));
    try std.testing.expectEqual(@as(usize, 1), w.pinnedCount());
    try std.testing.expect(w.group(g) != null);
    try std.testing.expectError(error.Pinned, w.groupOnto(t[1], t[2]));
    try std.testing.expectError(error.Pinned, w.groupTab(t[1]));
    try w.moveTab(t[1], .{ .group = .{ .id = g, .index = 0 } });
    try std.testing.expectEqual(@as(?Id, null), w.groupOf(t[1]));
    try w.check();
}

test "type to find keeps matching tabs and the groups that hold them" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 3);
    try w.setUserTitle(t[0], "api refactor");
    try w.setUserTitle(t[1], "release notes");
    try w.setUserTitle(t[2], "scratch");
    const g = try w.groupOnto(t[1], t[0]);
    w.setFolded(g, true);
    var rs: std.ArrayList(Row) = .empty;
    defer rs.deinit(t_alloc);
    try w.rowsMatching(&rs, "rel");
    try std.testing.expectEqual(@as(usize, 2), rs.items.len);
    try std.testing.expectEqual(Row{ .header = g }, rs.items[0]);
    try std.testing.expectEqual(Row{ .tab = t[1] }, rs.items[1]);
    rs.clearRetainingCapacity();
    try w.rowsMatching(&rs, "zzzz");
    try std.testing.expectEqual(@as(usize, 0), rs.items.len);
    try w.rowsMatching(&rs, "");
    try std.testing.expect(rs.items.len >= 2);
}

test "setPaneTitle with the same title keeps the stored string (no realloc)" {
    var w = Window.init(t_alloc);
    defer w.deinit();
    const t = try makeTabs(&w, 1);
    const p = w.tab(t[0]).?.active_pane;
    try w.setPaneTitle(p, "vim README");
    const first = w.paneRef(p).?.title.?.ptr;
    try w.setPaneTitle(p, "vim README");
    try std.testing.expect(w.paneRef(p).?.title.?.ptr == first);
    try w.setPaneTitle(p, "htop");
    try std.testing.expectEqualStrings("htop", w.paneRef(p).?.title.?);
}
