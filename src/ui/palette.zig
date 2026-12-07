//! The command palette (⌘K): one field over tabs, actions and recent chats, built on the picker that Go to File uses.
//! The list is a snapshot made when it opens; the chats are read again at each keystroke, since the scan of the agents'
//! session files finishes after the palette is up. Ranking is in model/palette.zig.
const std = @import("std");
const ws = @import("../model/workspace.zig");
const pm = @import("../model/palette.zig");
const history = @import("../model/history.zig");
const artifactui = @import("artifactui.zig");
const fileindex = @import("../model/fileindex.zig");
const textfile = @import("../model/textfile.zig");
const manager = @import("../agent/manager.zig");
const fsutil = @import("../agent/fsutil.zig");
const state_mod = @import("../agent/state.zig");
const window = @import("window.zig");
const keys = @import("keys.zig");
const commands = @import("commands.zig");
const picker = @import("picker.zig");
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

/// The actions the palette lists, in the order an empty query shows them. Everything has its menu title from `keys`.
const listed = [_]keys.Action{
    .new_tab,
    .new_window,
    .history_toggle,
    .artifacts_toggle,
    .jump_waiting,
    .open_notifications,
    .toggle_pin,
    .rename_tab,
    .new_group,
    .close_tab,
    .reopen_tab,
    .close_idle_agents,
    .save_preset,
    .check_updates,
    .stay_awake,
    .stop_agent,
    .reload_agent,
    .open_themes,
    .open_settings,
    .reload_config,
    .quick_open,
    .go_to_line,
    .open_folder,
    .open_welcome,
    .toggle_sidebar,
    .collapse_sidebar,
    .focus_sidebar,
    .toggle_panel,
    .new_panel_shell,
    .new_board,
    .save,
    .save_all,
    .zoom_in,
    .zoom_out,
    .zoom_reset,
    .next_tab,
    .prev_tab,
};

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
    /// Artifacts that match the query, copied into `hist_arena`.
    arts: []const artifactui.Match = &.{},
    hits: std.ArrayList(pm.Hit) = .empty,
    needle: [fileindex.max_query]u8 = undefined,
    needle_len: usize = 0,
    marks: [fileindex.max_query]u32 = undefined,
    marks_n: usize = 0,
};

pub fn show(w: *Win) void {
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
        .placeholder = "Search tabs, actions and chats",
        .empty = "No tab, action or chat matches",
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

fn tabSymbol(w: *Win, id: ws.Id) [:0]const u8 {
    const t = w.model.tab(id) orelse return "terminal";
    if (manager.entryOfTab(w, id) != null) return "sparkles";
    return switch (t.kind()) {
        .board => "square.grid.2x2",
        .file => textfile.symbolFor(std.fs.path.basename(w.model.filePathOf(id) orelse ""), false),
        .terminal => "terminal",
    };
}

/// The agent, the folder and the state of a tab, "Kiro · docs · Idle".
fn tabDetail(a: std.mem.Allocator, w: *Win, id: ws.Id) []const u8 {
    var parts: [3][]const u8 = undefined;
    var n: usize = 0;
    if (manager.entryOfTab(w, id)) |e| if (e.reading()) |r| {
        parts[n] = @import("../agent/state.zig").nameOf(r.provider);
        n += 1;
    };
    if (w.model.activeCwd(id)) |c| if (c.len > 0) {
        parts[n] = std.fs.path.basename(c);
        n += 1;
    };
    if (manager.agentState(w, id)) |s| {
        const name = state_mod.rowStateName(s);
        if (name.len > 0) {
            parts[n] = name;
            n += 1;
        }
    }
    return std.mem.join(a, " \u{b7} ", parts[0..n]) catch "";
}

fn build(p: *Palette, w: *Win) !void {
    const a = p.arena.allocator();
    var i: usize = 0;
    while (w.model.tabAtFlat(i)) |id| : (i += 1) {
        try p.items.append(gpa, .{ .kind = .tab, .title = try a.dupe(u8, w.model.displayTitle(id)), .detail = tabDetail(a, w, id), .id = id });
    }
    for (listed) |act| {
        var tb: [32]u8 = undefined;
        var kb: [24]u8 = undefined;
        const key: []const u8 = if (keys.triggerFor(act)) |t| try a.dupe(u8, keys.formatTrigger(t, &kb)) else "";
        try p.items.append(gpa, .{ .kind = .action, .title = keys.actionTitle(act, &tb), .key = key, .id = commands.code(act) });
    }
    try p.items.append(gpa, .{ .kind = .action, .title = "Start Claude in This Tab", .id = start_claude });
    try p.items.append(gpa, .{ .kind = .action, .title = "Start Kiro in This Tab", .id = start_kiro });
    if (manager.enabled(.codex)) try p.items.append(gpa, .{ .kind = .action, .title = "Start Codex in This Tab", .id = start_codex });
    const infos = presets.list(a);
    const names = try a.alloc([]const u8, infos.len);
    for (infos, names, 0..) |info, *n, k| {
        n.* = info.name;
        var db: [96]u8 = undefined;
        try p.items.append(gpa, .{ .kind = .action, .title = try std.fmt.allocPrint(a, "Open Preset: {s}", .{info.name}), .detail = try a.dupe(u8, presets.detail(&db, info)), .id = preset_base + k });
    }
    p.preset_names = names;
    p.base = p.items.items.len;
}

/// The newest chats, copied: a scan that ends while the palette is open frees the list the manager hands out.
fn snapshotHistory(p: *Palette, text: []const u8) void {
    p.items.shrinkRetainingCapacity(p.base);
    p.sums.clearRetainingCapacity();
    _ = p.hist_arena.reset(.retain_capacity);
    // Artifacts: only once something is typed, so the empty palette stays as it was.
    p.arts = &.{};
    if (std.mem.trim(u8, text, " \t").len > 0) {
        p.arts = artifactui.matches(p.hist_arena.allocator(), text, 12);
        for (p.arts, 0..) |m, i| p.items.append(gpa, .{ .kind = .artifact, .title = m.title, .detail = m.detail, .id = i }) catch break;
    }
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
        const detail = std.fmt.allocPrint(a, "{s} \u{b7} {s} \u{b7} {s}", .{ @import("../agent/state.zig").nameOf(s.provider), std.fs.path.basename(s.folder), history.ageText(&ab, fsutil.now(), s.updated) }) catch return;
        const title = a.dupe(u8, history.displayTitle(store, copy)) catch return;
        p.sums.append(gpa, copy) catch return;
        p.items.append(gpa, .{ .kind = .history, .title = title, .detail = detail, .id = p.sums.items.len - 1 }) catch return;
    }
}

fn query(ctx: ?*anyopaque, text: []const u8) void {
    const p = of(ctx);
    snapshotHistory(p, text);
    p.needle_len = pm.compact(text, &p.needle).len;
    pm.rank(gpa, p.items.items, text, &p.hits) catch p.hits.clearRetainingCapacity();
}

fn count(ctx: ?*anyopaque) usize {
    return of(ctx).hits.items.len;
}

fn section(ctx: ?*anyopaque, i: usize) []const u8 {
    const p = of(ctx);
    if (i >= p.hits.items.len) return "";
    return pm.sectionName(p.items.items[p.hits.items[i].item].kind);
}

fn row(ctx: ?*anyopaque, i: usize) picker.Row {
    const p = of(ctx);
    const w = window.byUid(p.uid);
    const it = p.items.items[p.hits.items[i].item];
    var r = picker.Row{ .title = it.title, .detail = it.detail, .key = it.key, .symbol = switch (it.kind) {
        .tab => if (w) |win| tabSymbol(win, it.id) else "terminal",
        .action => "command",
        .history => "clock.arrow.circlepath",
        .artifact => "doc.richtext",
    } };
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
        .artifact => if (it.id < p.arts.len) artifactui.openById(w, p.arts[it.id].id),
    }
}

fn closed(ctx: ?*anyopaque) void {
    free(of(ctx));
}
