//! The command palette (⌘K): one field over tabs, every action, the settings, recent chats and folders, built on the picker that Go to File uses.
//! The list is a snapshot made when it opens; the chats are read again at each keystroke, since the scan of the agents'
//! session files finishes after the palette is up. Ranking is in model/palette.zig.
const std = @import("std");
const ws = @import("../model/workspace.zig");
const pm = @import("../model/palette.zig");
const history = @import("../model/history.zig");
const fileindex = @import("../model/fileindex.zig");
const textfile = @import("../model/textfile.zig");
const manager = @import("../agent/manager.zig");
const fsutil = @import("../agent/fsutil.zig");
const welcome = @import("welcome.zig");
const program = @import("../agent/program.zig");
const state_mod = @import("../agent/state.zig");
const window = @import("window.zig");
const keys = @import("keys.zig");
const commands = @import("commands.zig");
const picker = @import("picker.zig");
const sidebar = @import("sidebar.zig");
const settings_model = @import("../model/settings.zig");
const runtime = @import("../ghostty/runtime.zig");
const presets = @import("presets.zig");
const Win = window.Win;
const gpa = std.heap.c_allocator;

/// Items that are not a key-table action: the id counts up from here.
const special_base: usize = 1 << 24;
const start_claude = special_base;
const start_kiro = special_base + 1;
const start_codex = special_base + 5;
/// A saved preset: this plus its place in `Palette.presets`.
const preset_base = special_base + 16;

const max_history = 60;

const Palette = struct {
    uid: u64,
    /// Strings of the tab and action items.
    arena: std.heap.ArenaAllocator,
    /// Strings and summaries of the chats, replaced at each keystroke.
    hist_arena: std.heap.ArenaAllocator,
    items: std.ArrayList(pm.Item) = .empty,
    /// The names of the saved presets, from the arena.
    preset_names: []const []const u8 = &.{},
    /// Items before the chats.
    base: usize = 0,
    sums: std.ArrayList(history.Summary) = .empty,
    hits: std.ArrayList(pm.Hit) = .empty,
    face: sidebar.FaceBuf = .{},
    needle: [fileindex.max_query]u8 = undefined,
    needle_len: usize = 0,
    marks: [fileindex.max_query]u32 = undefined,
    marks_n: usize = 0,
    scope: pm.Scope = .all,
    /// The folders of the folder scope: the open tabs' and the recent ones, from the arena.
    folder_paths: []const []const u8 = &.{},
};

pub fn show(w: *Win) void {
    welcome.mark(.palette);
    const p = gpa.create(Palette) catch return;
    p.* = .{ .uid = w.uid, .arena = .init(gpa), .hist_arena = .init(gpa) };
    build(p, w) catch {
        free(p);
        return;
    };
    // The scan of the session files runs in the background; the chats appear with the next keystroke.
    manager.refreshListing();
    picker.show(w, .{
        .ctx = p,
        .label = "Command palette",
        .tall = true,
        .placeholder = "Search tabs, actions, chats and settings",
        .placeholder_fn = if (runtime.settings.palette_scopes) placeholderFor else null,
        .chips_fn = if (runtime.settings.palette_scopes) chips else null,
        .chip_pick = if (runtime.settings.palette_scopes) chipPick else null,
        .tab_fn = if (runtime.settings.palette_scopes) tabCycle else null,
        .empty = "Nothing matches. Try \u{201C}split\u{201D} or a project name.",
        .query = query,
        .count = count,
        .row = row,
        .pick = pick,
        .closed = closed,
        .section_fn = section,
    });
}

fn free(p: *Palette) void {
    p.items.deinit(gpa);
    p.sums.deinit(gpa);
    p.hits.deinit(gpa);
    p.arena.deinit();
    p.hist_arena.deinit();
    gpa.destroy(p);
}

fn of(ctx: ?*anyopaque) *Palette {
    return @ptrCast(@alignCast(ctx.?));
}

/// The words that find a tab without being drawn: its agent, the login and the state, "Kiro work Idle".
fn tabWords(a: std.mem.Allocator, w: *Win, id: ws.Id) []const u8 {
    var parts: [3][]const u8 = @splat("");
    if (manager.entryOfTab(w, id)) |e| if (e.reading()) |r| {
        parts[0] = state_mod.nameOf(r.provider);
        parts[1] = manager.accountLabelOf(e) orelse "";
    };
    if (manager.agentState(w, id)) |s| parts[2] = state_mod.rowStateName(s);
    return std.mem.join(a, " ", &parts) catch "";
}

fn addFolder(a: std.mem.Allocator, list: *std.ArrayList([]const u8), path: []const u8) !void {
    for (list.items) |f| if (std.mem.eql(u8, f, path)) return;
    try list.append(a, try a.dupe(u8, path));
}

fn build(p: *Palette, w: *Win) !void {
    const a = p.arena.allocator();
    const now = fsutil.now();
    var i: usize = 0;
    var here: ?pm.Item = null;
    while (w.model.tabAtFlat(i)) |id| : (i += 1) {
        const st: pm.State = if (!runtime.settings.palette_state) .none else if (manager.tabGroup(w, id)) |g| switch (g) {
            .needs_you => .needs_you,
            .working => .working,
            .done => .done,
            .idle => .idle,
        } else .none;
        var fb: sidebar.FaceBuf = undefined;
        const face = sidebar.faceOf(w, id, &fb) orelse continue;
        var kb: [24]u8 = undefined;
        // A tab that waits says for how long; the others say the key that opens them.
        const key: []const u8 = if (st == .needs_you) blk: {
            const since = if (manager.entryOfTab(w, id)) |e| e.state.needs_since else 0;
            break :blk if (since > 0) state_mod.elapsedText(&kb, now - since) else "";
        } else if (i < 9) (if (keys.triggerFor(.{ .goto_tab = @intCast(i + 1) })) |t| keys.formatTrigger(t, &kb) else "") else "";
        const it = pm.Item{ .kind = .tab, .title = try a.dupe(u8, face.title), .detail = try a.dupe(u8, face.rest), .also = tabWords(a, w, id), .key = try a.dupe(u8, key), .id = id, .state = st };
        // The tab in front comes last: going to it changes nothing.
        if (id == w.model.active) here = it else try p.items.append(gpa, it);
    }
    if (here) |it| try p.items.append(gpa, it);
    var acts: [keys.max_listed]keys.Action = undefined;
    for (keys.listed(&acts)) |act| {
        var tb: [32]u8 = undefined;
        var kb: [24]u8 = undefined;
        // The other word people type for an action whose title does not hold it.
        const also: []const u8 = switch (act) {
            .history_toggle => "History",
            .collapse_sidebar => "Collapse sidebar icon rail",
            .open_settings => "Preferences",
            .open_themes => "Appearance colours",
            .jump_waiting => "Next waiting agent",
            else => "",
        };
        try p.items.append(gpa, .{ .kind = .action, .title = keys.actionTitle(act, &tb), .also = also, .key = try a.dupe(u8, commands.shortcutOf(act, &kb)), .id = commands.code(act) });
    }
    try p.items.append(gpa, .{ .kind = .action, .title = "Start Claude in this tab", .id = start_claude });
    try p.items.append(gpa, .{ .kind = .action, .title = "Start Kiro in this tab", .id = start_kiro });
    if (manager.enabled(.codex)) try p.items.append(gpa, .{ .kind = .action, .title = "Start Codex in this tab", .id = start_codex });
    const infos = presets.list(a);
    const names = try a.alloc([]const u8, infos.len);
    for (infos, names, 0..) |info, *n, k| {
        n.* = info.name;
        var db: [96]u8 = undefined;
        try p.items.append(gpa, .{ .kind = .action, .title = try std.fmt.allocPrint(a, "Open preset: {s}", .{info.name}), .detail = try a.dupe(u8, presets.detail(&db, info)), .id = preset_base + k });
    }
    p.preset_names = names;
    for (settings_model.items, 0..) |it, k| try p.items.append(gpa, .{ .kind = .setting, .title = it.title, .detail = try std.fmt.allocPrint(a, "Settings \u{203A} {s}", .{it.page.title()}), .also = it.card, .id = k });
    // The folders of the open tabs, then the recent ones, each once.
    var paths: std.ArrayList([]const u8) = .empty;
    var k: usize = 0;
    while (w.model.tabAtFlat(k)) |id| : (k += 1) if (w.model.activeCwd(id)) |c| if (c.len > 0) try addFolder(a, &paths, c);
    for (welcome.recentFolders()) |f| try addFolder(a, &paths, f);
    p.folder_paths = paths.items;
    for (paths.items, 0..) |f, fi| {
        var pb: [64]u8 = undefined;
        try p.items.append(gpa, .{ .kind = .folder, .title = std.fs.path.basename(f), .detail = try a.dupe(u8, program.shortPath(&pb, f, fsutil.home())), .id = fi });
    }
    p.base = p.items.items.len;
}

/// The newest chats, copied: a scan that ends while the palette is open frees the list the manager hands out.
fn snapshotHistory(p: *Palette, _: []const u8) void {
    p.items.shrinkRetainingCapacity(p.base);
    p.sums.clearRetainingCapacity();
    _ = p.hist_arena.reset(.retain_capacity);
    const sums = manager.sessions();
    if (sums.len == 0) return;
    const store = manager.storePtr();
    const idx = history.filter(gpa, store, sums, .{ .now = fsutil.now() }) catch return;
    defer gpa.free(idx);
    const a = p.hist_arena.allocator();
    for (idx[0..@min(idx.len, max_history)]) |k| {
        const s = sums[k];
        const copy = history.Summary{
            .provider = s.provider,
            .id = a.dupe(u8, s.id) catch return,
            .title = a.dupe(u8, s.title) catch return,
            .updated = s.updated,
            .created = s.created,
            .folder = a.dupe(u8, s.folder) catch return,
        };
        var ab: [16]u8 = undefined;
        const who = (if (s.provider == .claude) manager.accountLabelOfSlot(s.account) else null) orelse "";
        const also = std.fmt.allocPrint(a, "{s} {s}", .{ state_mod.nameOf(s.provider), who }) catch return;
        const age = a.dupe(u8, history.ageText(&ab, fsutil.now(), s.updated)) catch return;
        const title = a.dupe(u8, history.displayTitle(store, copy)) catch return;
        p.sums.append(gpa, copy) catch return;
        p.items.append(gpa, .{ .kind = .history, .title = title, .detail = std.fs.path.basename(copy.folder), .also = also, .key = age, .id = p.sums.items.len - 1 }) catch return;
    }
}

fn query(ctx: ?*anyopaque, typed: []const u8) void {
    const p = of(ctx);
    var text = typed;
    // A typed @, > or / takes the first place of the field and becomes a chip (round 2, 3f-A).
    if (runtime.settings.palette_scopes) if (pm.prefixScope(typed)) |ps| {
        p.scope = ps.scope;
        text = ps.rest;
        picker.setText(text);
    };
    // The chats are only listed in the plain scope: a scan result must not land in the other lists.
    if (p.scope == .all) snapshotHistory(p, text) else p.items.shrinkRetainingCapacity(p.base);
    p.needle_len = pm.compact(text, &p.needle).len;
    pm.rankIn(gpa, p.items.items, p.scope, text, &p.hits) catch p.hits.clearRetainingCapacity();
}

fn placeholderFor(ctx: ?*anyopaque, _: []u8) []const u8 {
    return switch (of(ctx).scope) {
        .all => "Search tabs, actions, chats and settings",
        .tabs => "Search tabs",
        .actions => "Search actions",
        .folders => "Search folders",
        .needs => "Tabs that need you",
    };
}

const scopes = [_]pm.Scope{ .all, .tabs, .actions, .folders, .needs };

fn chips(ctx: ?*anyopaque, out: *[picker.max_chips]picker.Chip) usize {
    const p = of(ctx);
    for (scopes, 0..) |sc, i| out[i] = .{ .label = sc.label(), .on = sc == p.scope };
    return scopes.len;
}

fn setScope(p: *Palette, sc: pm.Scope) void {
    p.scope = sc;
    query(p, "");
    picker.setText("");
    picker.refresh();
}

fn chipPick(ctx: ?*anyopaque, i: usize) void {
    if (i < scopes.len) setScope(of(ctx), scopes[i]);
}

fn tabCycle(ctx: ?*anyopaque) void {
    const p = of(ctx);
    setScope(p, p.scope.next());
}

fn count(ctx: ?*anyopaque) usize {
    return of(ctx).hits.items.len;
}

fn section(ctx: ?*anyopaque, i: usize) []const u8 {
    const p = of(ctx);
    if (i >= p.hits.items.len) return "";
    return pm.sectionName(pm.groupOf(p.items.items[p.hits.items[i].item]), p.needle_len > 0);
}

fn row(ctx: ?*anyopaque, i: usize) picker.Row {
    const p = of(ctx);
    const it = p.items.items[p.hits.items[i].item];
    var r = picker.Row{ .title = it.title, .detail = it.detail, .key = it.key, .symbol = switch (it.kind) {
        .tab => "terminal",
        .action => if (it.id >= preset_base) "square.stack" else if (commands.fromCode(it.id)) |act| keys.symbolOf(act) else "sparkles",
        .setting => "gearshape",
        .history => "clock",
        .folder => "folder",
    } };
    switch (it.kind) {
        .tab => if (window.byUid(p.uid)) |w| {
            r.tab = sidebar.faceOf(w, it.id, &p.face);
            if (r.tab) |*t| if (!runtime.settings.palette_state) {
                t.word = .none;
            };
        },
        .history => r.logo = p.sums.items[it.id].provider,
        else => {},
    }
    p.marks_n = 0;
    if (p.needle_len > 0) if (fileindex.match(p.needle[0..p.needle_len], it.title, &p.marks)) |m| {
        p.marks_n = m.n;
        r.title_marks = p.marks[0..p.marks_n];
    };
    return r;
}

fn pick(ctx: ?*anyopaque, i: usize) void {
    const p = of(ctx);
    const w = window.byUid(p.uid) orelse return;
    if (i >= p.hits.items.len) return;
    const it = p.items.items[p.hits.items[i].item];
    switch (it.kind) {
        .tab => if (w.model.tab(it.id) != null) commands.selectTab(w, it.id),
        .action => switch (it.id) {
            start_claude => manager.launch(w, .claude),
            start_kiro => manager.launch(w, .kiro),
            start_codex => manager.launch(w, .codex),
            preset_base...preset_base + 4095 => if (it.id - preset_base < p.preset_names.len) {
                _ = presets.open(p.preset_names[it.id - preset_base]);
            },
            else => if (commands.fromCode(it.id)) |act| commands.run(act),
        },
        .history => if (it.id < p.sums.items.len) manager.openSession(w, p.sums.items[it.id]),
        .setting => if (it.id < settings_model.items.len) @import("settings.zig").show(settings_model.items[it.id].page),
        .folder => if (it.id < p.folder_paths.len) {
            _ = window.openFolder(p.folder_paths[it.id]) catch {};
        },
    }
}

fn closed(ctx: ?*anyopaque) void {
    free(of(ctx));
}
