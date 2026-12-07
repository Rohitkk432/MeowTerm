//! Session file: windows, groups, tabs, titles, icons, colours, split layout and each pane's cwd.
//! Pure Zig. The UI writes it after every model change and reads it at launch. A bad or missing
//! file is not an error for the app: `parse` fails and the caller opens one fresh window.
const std = @import("std");
const ws = @import("workspace.zig");
const panes = @import("panes.zig");
const look = @import("../ui/look.zig");

pub const Meta = struct {
    x: f64 = 200,
    y: f64 = 200,
    w: f64 = look.window.default_w,
    h: f64 = look.window.default_h,
    sidebar_visible: bool = true,
    sidebar_width: f64 = 220,
    collapsed: bool = false,
};

const PaneSnap = struct {
    cwd: ?[]const u8 = null,
    /// "file" or "slot"; absent for a terminal.
    kind: ?[]const u8 = null,
    /// A file pane's path.
    path: ?[]const u8 = null,
    preview: ?bool = null,
    /// A board section: its name, and its tiles are `children[0]`.
    section: ?[]const u8 = null,
    swatch: ?u8 = null,
    /// "h" (side by side) or "v" (stacked) for a split, absent for a leaf.
    dir: ?[]const u8 = null,
    /// Share of the first child, for a split.
    ratio: ?f32 = null,
    /// A board split with one side pinned at a chip's height: "a" or "b".
    pin: ?[]const u8 = null,
    children: []const PaneSnap = &.{},
};

const TabSnap = struct {
    title: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    color: ?u8 = null,
    /// Absent in older session files: not pinned.
    pinned: bool = false,
    /// Only in a workspace preset: "claude" or "kiro" when the tab runs that agent. A session file never sets it.
    agent: ?[]const u8 = null,
    active_pane: usize = 0,
    panes: PaneSnap = .{},
};

const GroupSnap = struct {
    name: []const u8,
    color: u8 = 0,
    icon: ?[]const u8 = null,
    folded: bool = false,
    tabs: []const TabSnap = &.{},
};

const ItemSnap = struct { tab: ?TabSnap = null, group: ?GroupSnap = null };

const ShellSnap = struct { cwd: ?[]const u8 = null, name: ?[]const u8 = null };

const PanelSnap = struct {
    visible: bool = false,
    height: f64 = 0,
    maximized: bool = false,
    active: usize = 0,
    shells: []const ShellSnap = &.{},
};

const WinSnap = struct {
    meta: Meta = .{},
    /// R1: the folder this window belongs to.
    folder: ?[]const u8 = null,
    panel: ?PanelSnap = null,
    /// Index of the active tab counting every tab.
    active: usize = 0,
    items: []const ItemSnap = &.{},
};

const Session = struct { version: u32 = 1, windows: []const WinSnap = &.{} };

pub const Entry = struct { win: *const ws.Window, meta: Meta };

fn snapPane(a: std.mem.Allocator, n: *const panes.Node) !PaneSnap {
    switch (n.*) {
        .leaf => |p| return .{
            .cwd = p.cwd,
            .kind = switch (p.kind) {
                .terminal => null,
                .file => "file",
                .slot => "slot",
            },
            .path = p.path,
            .preview = if (p.kind == .file and p.preview) true else null,
        },
        .split => |s| {
            const kids = try a.alloc(PaneSnap, 2);
            kids[0] = try snapPane(a, s.a);
            kids[1] = try snapPane(a, s.b);
            return .{ .dir = if (s.dir == .horizontal) "h" else "v", .ratio = s.ratio, .pin = switch (s.pin) {
                .none => null,
                .a => "a",
                .b => "b",
            }, .children = kids };
        },
        .section => |s| {
            const kids = try a.alloc(PaneSnap, 1);
            kids[0] = try snapPane(a, s.child);
            return .{ .section = s.name, .swatch = if (s.swatch > 0) s.swatch else null, .children = kids };
        },
    }
}

/// The agent a tab of a preset runs.
pub const TabAgent = struct { tab: ws.Id, claude: bool, codex: bool = false };

fn agentOf(list: []const TabAgent, tab: ws.Id) ?[]const u8 {
    for (list) |x| if (x.tab == tab) return if (x.codex) "codex" else if (x.claude) "claude" else "kiro";
    return null;
}

fn snapTab(a: std.mem.Allocator, t: *const ws.Tab, agents: []const TabAgent) !TabSnap {
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(t.panes.gpa);
    try t.panes.leaves(&leaves);
    return .{
        .title = t.user_title,
        .icon = t.icon,
        .color = t.color,
        .pinned = t.pinned,
        .agent = agentOf(agents, t.id),
        .active_pane = std.mem.indexOfScalar(ws.Id, leaves.items, t.active_pane) orelse 0,
        .panes = try snapPane(a, t.panes.root),
    };
}

/// One window as a snapshot. `agents` marks the tabs of a preset that run an agent.
fn snapWindow(a: std.mem.Allocator, win: *const ws.Window, meta: Meta, agents: []const TabAgent) !WinSnap {
    var items: std.ArrayList(ItemSnap) = .empty;
    var flat: usize = 0;
    var active: usize = 0;
    for (win.items.items) |it| switch (it) {
        .tab => |*t| {
            if (t.id == win.active) active = flat;
            flat += 1;
            try items.append(a, .{ .tab = try snapTab(a, t, agents) });
        },
        .group => |*g| {
            const tabs = try a.alloc(TabSnap, g.tabs.items.len);
            for (g.tabs.items, tabs) |*t, *o| {
                if (t.id == win.active) active = flat;
                flat += 1;
                o.* = try snapTab(a, t, agents);
            }
            try items.append(a, .{ .group = .{ .name = g.name, .color = g.color, .icon = g.icon, .folded = g.folded, .tabs = tabs } });
        },
    };
    var panel: ?PanelSnap = null;
    if (win.panel.shells.items.len > 0 or win.panel.height > 0) {
        const shells = try a.alloc(ShellSnap, win.panel.shells.items.len);
        var act: usize = 0;
        for (win.panel.shells.items, shells, 0..) |sh, *o, i| {
            o.* = .{ .cwd = sh.pane.cwd, .name = sh.name };
            if (sh.pane.id == win.panel.active) act = i;
        }
        panel = .{ .visible = win.panel.visible, .height = win.panel.height, .maximized = win.panel.maximized, .active = act, .shells = shells };
    }
    return .{ .meta = meta, .folder = win.folder, .panel = panel, .active = active, .items = items.items };
}

/// The session as JSON text. The caller frees it.
pub fn serialize(gpa: std.mem.Allocator, entries: []const Entry) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const wins = try a.alloc(WinSnap, entries.len);
    for (entries, wins) |e, *out| out.* = try snapWindow(a, e.win, e.meta, &.{});
    return std.json.Stringify.valueAlloc(gpa, Session{ .windows = wins }, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
}

pub const Restored = struct { meta: Meta, win: ws.Window };

/// The nodes of a saved pane tree, with fresh ids.
fn buildNode(w: *ws.Window, snap: PaneSnap) !*panes.Node {
    const gpa = w.gpa;
    const n = try gpa.create(panes.Node);
    errdefer gpa.destroy(n);
    if (snap.section) |name| {
        const nm = try gpa.dupe(u8, name);
        errdefer gpa.free(nm);
        const child = try buildNode(w, if (snap.children.len == 1) snap.children[0] else .{ .kind = "slot" });
        n.* = .{ .section = .{ .id = w.newId(), .name = nm, .swatch = @min(snap.swatch orelse 0, 5), .child = child } };
    } else if (snap.children.len == 2) {
        const a = try buildNode(w, snap.children[0]);
        errdefer panes.Tree.freeNode(gpa, a);
        const b = try buildNode(w, snap.children[1]);
        const dir: panes.Dir = if (snap.dir != null and std.mem.eql(u8, snap.dir.?, "v")) .vertical else .horizontal;
        const pin: panes.Pin = if (snap.pin) |x| (if (std.mem.eql(u8, x, "a")) .a else if (std.mem.eql(u8, x, "b")) .b else .none) else .none;
        // A board's tile may be smaller than the 10 percent floor (a chip, a pinned one).
        const floor: f32 = if (pin != .none) 0.01 else @floatCast(panes.min_ratio);
        const ratio = std.math.clamp(snap.ratio orelse 0.5, floor, 1 - floor);
        n.* = .{ .split = .{ .dir = dir, .ratio = ratio, .a = a, .b = b, .pin = pin } };
    } else {
        const kind: panes.Kind = if (snap.kind) |k| (if (std.mem.eql(u8, k, "file")) .file else if (std.mem.eql(u8, k, "slot")) .slot else .terminal) else .terminal;
        const cwd: ?[]u8 = if (snap.cwd) |c| try gpa.dupe(u8, c) else null;
        errdefer if (cwd) |c| gpa.free(c);
        // A file without a path has nothing to show: it becomes a slot on a board, a terminal elsewhere.
        const path: ?[]u8 = if (kind == .file) (if (snap.path) |x| try gpa.dupe(u8, x) else null) else null;
        errdefer if (path) |x| gpa.free(x);
        n.* = .{ .leaf = .{ .id = w.newId(), .cwd = cwd, .kind = if (kind == .file and path == null) .terminal else kind, .path = path, .preview = snap.preview orelse false } };
    }
    return n;
}

fn buildTab(w: *ws.Window, s: TabSnap) !ws.Tab {
    const root = try buildNode(w, s.panes);
    var tree = panes.Tree{ .gpa = w.gpa, .root = root };
    errdefer tree.deinit();
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(w.gpa);
    try tree.leaves(&leaves);
    var t = ws.Tab{ .id = w.newId(), .panes = tree, .active_pane = leaves.items[@min(s.active_pane, leaves.items.len - 1)] };
    errdefer if (t.user_title) |x| w.gpa.free(x);
    if (s.title) |x| t.user_title = try w.gpa.dupe(u8, x);
    errdefer if (t.icon) |x| w.gpa.free(x);
    if (s.icon) |x| t.icon = try w.gpa.dupe(u8, x);
    t.color = if (s.color) |c| c % ws.color_count else null;
    t.pinned = s.pinned;
    return t;
}

/// Adds a tab built from `t` to `w`, in group `gid`; a preset tab that runs an agent is listed in `agents`.
fn adoptSnap(w: *ws.Window, gid: ?ws.Id, t: TabSnap, agents: ?*std.ArrayList(TabAgent)) !void {
    const tab = try buildTab(w, t);
    if (agents) |l| if (t.agent) |name| try l.append(w.gpa, .{ .tab = tab.id, .claude = std.mem.eql(u8, name, "claude"), .codex = std.mem.eql(u8, name, "codex") });
    try w.adoptTab(gid, tab);
}

/// The window of one snapshot, or null when it holds no tab. Caller owns it.
fn buildWindow(gpa: std.mem.Allocator, ws_: WinSnap, agents: ?*std.ArrayList(TabAgent)) !?Restored {
    var w = ws.Window.init(gpa);
    errdefer w.deinit();
    if (ws_.folder) |f| try w.setFolder(f);
    if (ws_.panel) |p| {
        w.panel.height = p.height;
        w.panel.maximized = p.maximized and p.shells.len > 0;
        for (p.shells) |sh| {
            const id = try w.newShell(sh.cwd);
            if (sh.name) |n| try w.renameShell(id, n);
        }
        if (p.shells.len > 0) w.panel.active = w.panel.shells.items[@min(p.active, p.shells.len - 1)].pane.id;
        w.panel.visible = p.visible and p.shells.len > 0;
    }
    for (ws_.items) |it| {
        if (it.tab) |t| try adoptSnap(&w, null, t, agents);
        if (it.group) |g| {
            const gid = try w.adoptGroup(g.name, g.color, g.icon, g.folded);
            for (g.tabs) |t| try adoptSnap(&w, gid, t, agents);
        }
    }
    // A session file edited by hand may hold a pin out of place.
    w.normalizePins();
    var flat: usize = 0;
    for (w.items.items) |item| switch (item) {
        .tab => |t| {
            if (flat == ws_.active) w.select(t.id);
            flat += 1;
        },
        .group => |g| for (g.tabs.items) |t| {
            if (flat == ws_.active) w.select(t.id);
            flat += 1;
        },
    };
    if (w.tabCount() == 0) { // a window with no tab is not restored
        w.deinit();
        return null;
    }
    if (w.active == 0) w.select(w.tabAtFlat(0).?);
    // select unfolds the active tab's group; the saved fold state wins.
    for (ws_.items, w.items.items) |snap, *item| {
        if (snap.group) |g| item.group.folded = g.folded;
    }
    return .{ .meta = ws_.meta, .win = w };
}

/// Windows from session text. The caller owns each returned model and the slice.
pub fn parse(gpa: std.mem.Allocator, bytes: []const u8) ![]Restored {
    const parsed = try std.json.parseFromSlice(Session, gpa, bytes, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    var out: std.ArrayList(Restored) = .empty;
    errdefer {
        for (out.items) |*r| r.win.deinit();
        out.deinit(gpa);
    }
    for (parsed.value.windows) |ws_| {
        if (try buildWindow(gpa, ws_, null)) |r| try out.append(gpa, r);
    }
    return out.toOwnedSlice(gpa);
}

// Workspace presets: a named window layout in a plain JSON file next to the config. The window is saved like a session
// window (folder, groups, tab titles, splits, each pane's folder), and a tab that runs an agent carries its name.

const PresetSnap = struct { name: []const u8, window: WinSnap };
const PresetFile = struct { version: u32 = 1, presets: []const PresetSnap = &.{} };

fn readPresets(a: std.mem.Allocator, bytes: []const u8) []const PresetSnap {
    if (bytes.len == 0) return &.{};
    const f = std.json.parseFromSliceLeaky(PresetFile, a, bytes, .{ .ignore_unknown_fields = true }) catch return &.{};
    return f.presets;
}

fn writePresets(gpa: std.mem.Allocator, list: []const PresetSnap) ![]u8 {
    return std.json.Stringify.valueAlloc(gpa, PresetFile{ .presets = list }, .{ .whitespace = .indent_2, .emit_null_optional_fields = false });
}

/// `existing` (the presets file text, or empty) with `win` stored under `name`, replacing a preset of the same name
/// (letters compared without case). Caller frees.
pub fn savePreset(gpa: std.mem.Allocator, existing: []const u8, name: []const u8, win: *const ws.Window, agents: []const TabAgent) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const old = readPresets(a, existing);
    var list: std.ArrayList(PresetSnap) = .empty;
    for (old) |p| if (!std.ascii.eqlIgnoreCase(p.name, name)) try list.append(a, p);
    try list.append(a, .{ .name = name, .window = try snapWindow(a, win, .{}, agents) });
    return writePresets(gpa, list.items);
}

/// `existing` without the preset `name`. Caller frees.
pub fn removePreset(gpa: std.mem.Allocator, existing: []const u8, name: []const u8) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var list: std.ArrayList(PresetSnap) = .empty;
    for (readPresets(a, existing)) |p| if (!std.ascii.eqlIgnoreCase(p.name, name)) try list.append(a, p);
    return writePresets(gpa, list.items);
}

/// What a preset list shows: the name, how many tabs, and whether tabs run agents. Strings are allocated from `a`.
pub const PresetInfo = struct { name: []const u8, tabs: usize, claude: usize, kiro: usize, codex: usize = 0 };

pub fn listPresets(a: std.mem.Allocator, existing: []const u8) []PresetInfo {
    var out: std.ArrayList(PresetInfo) = .empty;
    for (readPresets(a, existing)) |p| {
        var info = PresetInfo{ .name = a.dupe(u8, p.name) catch continue, .tabs = 0, .claude = 0, .kiro = 0 };
        for (p.window.items) |it| {
            if (it.tab) |t| countTab(&info, t);
            if (it.group) |g| for (g.tabs) |t| countTab(&info, t);
        }
        out.append(a, info) catch break;
    }
    return out.items;
}

fn countTab(info: *PresetInfo, t: TabSnap) void {
    info.tabs += 1;
    if (t.agent) |n| {
        if (std.mem.eql(u8, n, "claude")) info.claude += 1 else if (std.mem.eql(u8, n, "codex")) info.codex += 1 else info.kiro += 1;
    }
}

pub const PresetOpen = struct { restored: Restored, agents: []TabAgent };

/// The window of preset `name` with the tabs that start an agent, or null when there is none. The caller owns both.
pub fn openPreset(gpa: std.mem.Allocator, existing: []const u8, name: []const u8) !?PresetOpen {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    for (readPresets(a, existing)) |p| {
        if (!std.ascii.eqlIgnoreCase(p.name, name)) continue;
        var agents: std.ArrayList(TabAgent) = .empty;
        errdefer agents.deinit(gpa);
        const r = (try buildWindow(gpa, p.window, &agents)) orelse return null;
        return .{ .restored = r, .agents = try agents.toOwnedSlice(gpa) };
    }
    return null;
}

/// Folder windows that are closed (R1: "tabs are saved per folder"). A closed folder window is
/// stored here by folder and comes back when that folder is opened again. At most `folder_cap`.
pub const folder_cap = 50;

fn freeRestored(gpa: std.mem.Allocator, list: []Restored) void {
    for (list) |*r| r.win.deinit();
    gpa.free(list);
}

/// `existing` (a session text, or empty) with `entry` stored under its folder, replacing an older
/// copy. The oldest folders drop out past the cap.
pub fn storeFolder(gpa: std.mem.Allocator, existing: []const u8, entry: Entry) ![]u8 {
    const folder = entry.win.folder orelse return error.NoFolder;
    const old: []Restored = if (existing.len == 0) try gpa.alloc(Restored, 0) else parse(gpa, existing) catch try gpa.alloc(Restored, 0);
    defer freeRestored(gpa, old);
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(gpa);
    for (old) |*r| {
        if (r.win.folder) |f| if (std.mem.eql(u8, f, folder)) continue;
        try entries.append(gpa, .{ .win = &r.win, .meta = r.meta });
    }
    if (entries.items.len >= folder_cap) _ = entries.orderedRemove(0);
    try entries.append(gpa, entry);
    return serialize(gpa, entries.items);
}

pub const Taken = struct { restored: Restored, rest: []u8 };

/// The stored window of `folder` and the text without it, or null when it is not stored.
pub fn takeFolder(gpa: std.mem.Allocator, existing: []const u8, folder: []const u8) !?Taken {
    if (existing.len == 0) return null;
    const all = try parse(gpa, existing);
    defer gpa.free(all);
    var found: ?usize = null;
    for (all, 0..) |r, i| if (r.win.folder) |f| if (std.mem.eql(u8, f, folder)) {
        found = i;
    };
    const idx = found orelse {
        for (all) |*r| r.win.deinit();
        return null;
    };
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(gpa);
    for (all, 0..) |*r, i| if (i != idx) try entries.append(gpa, .{ .win = &r.win, .meta = r.meta });
    const rest = serialize(gpa, entries.items) catch |e| {
        for (all) |*r| r.win.deinit();
        return e;
    };
    for (all, 0..) |*r, i| if (i != idx) r.win.deinit();
    return .{ .restored = all[idx], .rest = rest };
}

test "a session with groups, rename, splits and cwd survives a round trip" {
    const gpa = std.testing.allocator;
    var w = ws.Window.init(gpa);
    defer w.deinit();
    const a = try w.newTab(.{ .cwd = "/tmp/a" });
    const b = try w.newTab(.{ .cwd = "/tmp/b" });
    _ = try w.newTab(.{ .cwd = "/tmp/c" });
    const g = try w.groupOnto(b.tab, a.tab);
    try w.renameGroup(g, "work");
    w.setGroupColor(g, 4);
    try w.setUserTitle(a.tab, "build \"quoted\"");
    try w.setIcon(b.tab, "🐱");
    w.setColor(b.tab, 2);
    // A new pane above the first, and a dragged divider at 30 percent.
    _ = try w.splitPaneAt(b.tab, b.pane, .vertical, "/tmp/b2", true);
    panes.Tree.setRatio(w.tab(b.tab).?.panes.root, 0.3);
    w.select(b.tab);
    w.setFolded(g, true);

    const bytes = try serialize(gpa, &.{.{ .win = &w, .meta = .{ .x = 10, .y = 20, .w = 900, .h = 600, .sidebar_width = 260 } }});
    defer gpa.free(bytes);
    const got = try parse(gpa, bytes);
    defer {
        for (got) |*r| r.win.deinit();
        gpa.free(got);
    }
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqual(@as(f64, 260), got[0].meta.sidebar_width);
    const r = &got[0].win;
    try std.testing.expectEqual(@as(usize, 2), r.items.items.len);
    const rg = r.items.items[0].group;
    try std.testing.expectEqualStrings("work", rg.name);
    try std.testing.expectEqual(@as(u8, 4), rg.color);
    try std.testing.expectEqual(@as(usize, 2), rg.tabs.items.len);
    try std.testing.expectEqualStrings("build \"quoted\"", r.displayTitle(rg.tabs.items[0].id));
    try std.testing.expectEqualStrings("🐱", rg.tabs.items[1].icon.?);
    try std.testing.expectEqual(@as(?u8, 2), rg.tabs.items[1].color);
    try std.testing.expectEqual(@as(usize, 2), rg.tabs.items[1].panes.count());
    try std.testing.expectEqual(@as(f32, 0.3), rg.tabs.items[1].panes.root.split.ratio);
    try std.testing.expectEqualStrings("/tmp/b2", rg.tabs.items[1].panes.root.split.a.leaf.cwd.?);
    try std.testing.expectEqualStrings("/tmp/c", r.activeCwd(r.items.items[1].tab.id).?);
    try std.testing.expectEqual(rg.tabs.items[1].id, r.active);
    try r.check();
}

test "garbage is an error, not a crash" {
    try std.testing.expectError(error.SyntaxError, parse(std.testing.allocator, "not json"));
}

test "folder and panel survive a round trip" {
    const gpa = std.testing.allocator;
    var w = ws.Window.init(gpa);
    defer w.deinit();
    _ = try w.newTab(.{ .cwd = "/tmp/proj" });
    try w.setFolder("/tmp/proj");
    const a = try w.newShell("/tmp/proj/a");
    _ = try w.newShell("/tmp/proj/b");
    try w.renameShell(a, "logs");
    w.panel.height = 300;
    w.panel.active = a;
    const bytes = try serialize(gpa, &.{.{ .win = &w, .meta = .{} }});
    defer gpa.free(bytes);
    const got = try parse(gpa, bytes);
    defer freeRestored(gpa, got);
    const r = &got[0].win;
    try std.testing.expectEqualStrings("/tmp/proj", r.folder.?);
    try std.testing.expect(r.panel.visible);
    try std.testing.expectEqual(@as(f64, 300), r.panel.height);
    try std.testing.expectEqual(@as(usize, 2), r.panel.shells.items.len);
    try std.testing.expectEqualStrings("logs", r.shellTitle(r.panel.active));
    try std.testing.expectEqualStrings("/tmp/proj/b", r.panel.shells.items[1].pane.cwd.?);
}

test "closed folder windows are stored by folder and taken back once" {
    const gpa = std.testing.allocator;
    var a = ws.Window.init(gpa);
    defer a.deinit();
    _ = try a.newTab(.{ .cwd = "/x/a" });
    try a.setFolder("/x/a");
    var b = ws.Window.init(gpa);
    defer b.deinit();
    _ = try b.newTab(.{ .cwd = "/x/b" });
    _ = try b.newTab(.{ .cwd = "/x/b2" });
    try b.setFolder("/x/b");
    const one = try storeFolder(gpa, "", .{ .win = &a, .meta = .{} });
    defer gpa.free(one);
    const two = try storeFolder(gpa, one, .{ .win = &b, .meta = .{} });
    defer gpa.free(two);
    // Storing a folder again replaces it.
    const three = try storeFolder(gpa, two, .{ .win = &a, .meta = .{} });
    defer gpa.free(three);
    var taken = (try takeFolder(gpa, three, "/x/b")).?;
    defer {
        taken.restored.win.deinit();
        gpa.free(taken.rest);
    }
    try std.testing.expectEqual(@as(usize, 2), taken.restored.win.tabCount());
    try std.testing.expect((try takeFolder(gpa, taken.rest, "/x/b")) == null);
    var again = (try takeFolder(gpa, taken.rest, "/x/a")).?;
    defer {
        again.restored.win.deinit();
        gpa.free(again.rest);
    }
    try std.testing.expectEqual(@as(usize, 1), again.restored.win.tabCount());
    try std.testing.expect((try takeFolder(gpa, "", "/x/a")) == null);
    var plain = ws.Window.init(gpa);
    defer plain.deinit();
    try std.testing.expectError(error.NoFolder, storeFolder(gpa, "", .{ .win = &plain, .meta = .{} }));
}

test "file tabs, boards and boards survive a round trip" {
    const gpa = std.testing.allocator;
    var w = ws.Window.init(gpa);
    defer w.deinit();
    _ = try w.newTab(.{ .cwd = "/tmp/a" });
    const f = try w.openFile("/tmp/a/notes.md", false, .{});
    const b = try w.newBoard(.{});
    var ids: std.ArrayList(ws.Id) = .empty;
    defer ids.deinit(gpa);
    try w.tab(b.tab).?.panes.sectionIds(&ids);
    try w.fillSlot(b.tab, b.pane, .file, null, "/tmp/a/x.zig");
    const second = try w.addSection(b.tab, ids.items[0], .horizontal, false);
    try w.renameSection(b.tab, second, "Review");
    try w.setSwatch(b.tab, second, 3);
    const bytes = try serialize(gpa, &.{.{ .win = &w, .meta = .{} }});
    defer gpa.free(bytes);
    const got = try parse(gpa, bytes);
    defer {
        for (got) |*r| r.win.deinit();
        gpa.free(got);
    }
    const r = &got[0].win;
    try std.testing.expectEqual(@as(usize, 3), r.tabCount());
    const ft = r.tab(r.tabAtFlat(1).?).?;
    try std.testing.expectEqual(panes.Kind.file, ft.panes.find(ft.active_pane).?.kind);
    try std.testing.expectEqualStrings("notes.md", r.displayTitle(ft.id));
    try std.testing.expect(ft.panes.find(ft.active_pane).?.preview);
    const bt = r.tab(r.tabAtFlat(2).?).?;
    try std.testing.expect(bt.isBoard());
    var rids: std.ArrayList(ws.Id) = .empty;
    defer rids.deinit(gpa);
    try bt.panes.sectionIds(&rids);
    try std.testing.expectEqual(@as(usize, 2), rids.items.len);
    try std.testing.expectEqualStrings("Review", bt.panes.findSection(rids.items[1]).?.name);
    try std.testing.expectEqual(@as(u8, 3), bt.panes.findSection(rids.items[1]).?.swatch);
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    try bt.panes.leaves(&leaves);
    try std.testing.expectEqualStrings("/tmp/a/x.zig", bt.panes.find(leaves.items[0]).?.path.?);
    try std.testing.expectEqual(panes.Kind.slot, bt.panes.find(leaves.items[1]).?.kind);
    _ = f;
    try r.check();
}

test "a pinned tab stays pinned across a restart and an old file has none" {
    const gpa = std.testing.allocator;
    var w = ws.Window.init(gpa);
    defer w.deinit();
    const a = try w.newTab(.{ .cwd = "/tmp/a" });
    _ = try w.newTab(.{ .cwd = "/tmp/b" });
    try w.setPinned(a.tab, true);
    const bytes = try serialize(gpa, &.{.{ .win = &w, .meta = .{ .x = 0, .y = 0, .w = 800, .h = 600, .sidebar_width = 220 } }});
    defer gpa.free(bytes);
    const got = try parse(gpa, bytes);
    defer {
        for (got) |*r| r.win.deinit();
        gpa.free(got);
    }
    try std.testing.expectEqual(@as(usize, 1), got[0].win.pinnedCount());
    // A file written before pins existed has no `pinned` key.
    const old = try std.mem.replaceOwned(u8, gpa, bytes, "\"pinned\": true", "\"unknown\": 1");
    defer gpa.free(old);
    const got2 = try parse(gpa, old);
    defer {
        for (got2) |*r| r.win.deinit();
        gpa.free(got2);
    }
    try std.testing.expectEqual(@as(usize, 0), got2[0].win.pinnedCount());
}

test "a preset keeps its folder, groups, titles and agent tabs, and saving the same name replaces it" {
    const gpa = std.testing.allocator;
    var w = ws.Window.init(gpa);
    defer w.deinit();
    try w.setFolder("/work/api");
    const first = try w.newTab(.{ .cwd = "/work/api" });
    const second = try w.newTab(.{ .cwd = "/work/api/tests" });
    try w.setUserTitle(first.tab, "shell");
    var agents = [_]TabAgent{.{ .tab = second.tab, .claude = true }};
    const one = try savePreset(gpa, "", "api", &w, &agents);
    defer gpa.free(one);
    const two = try savePreset(gpa, one, "docs", &w, &.{});
    defer gpa.free(two);
    const three = try savePreset(gpa, two, "API", &w, &.{});
    defer gpa.free(three);
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const infos = listPresets(arena.allocator(), three);
    try std.testing.expectEqual(@as(usize, 2), infos.len);
    try std.testing.expectEqualStrings("docs", infos[0].name);
    try std.testing.expectEqualStrings("API", infos[1].name);
    const infos_two = listPresets(arena.allocator(), two);
    try std.testing.expectEqual(@as(usize, 2), infos_two[0].tabs);
    try std.testing.expectEqual(@as(usize, 1), infos_two[0].claude);
    var opened = (try openPreset(gpa, two, "api")).?;
    defer opened.restored.win.deinit();
    defer gpa.free(opened.agents);
    try std.testing.expectEqualStrings("/work/api", opened.restored.win.folder.?);
    try std.testing.expectEqual(@as(usize, 2), opened.restored.win.tabCount());
    try std.testing.expectEqual(@as(usize, 1), opened.agents.len);
    try std.testing.expect(opened.agents[0].claude);
    try std.testing.expect((try openPreset(gpa, two, "nope")) == null);
    const gone = try removePreset(gpa, two, "api");
    defer gpa.free(gone);
    try std.testing.expectEqual(@as(usize, 1), listPresets(arena.allocator(), gone).len);
}
