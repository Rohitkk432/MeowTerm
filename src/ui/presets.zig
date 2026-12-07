//! Workspace presets: "Save workspace as preset" stores the window (folder, groups, tab titles, splits, each pane's
//! folder and which tabs run an agent) under a name in `presets.json` next to the config. A preset opens in a new window,
//! from the Welcome window or the command palette. Agent tabs start their agent when the shell shows a prompt.
//! The file is plain text: edit it, copy it, share it.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const paths = @import("../app/paths.zig");
const persist = @import("../model/persist.zig");
const ws = @import("../model/workspace.zig");
const manager = @import("../agent/manager.zig");
const overlay = @import("overlay.zig");
const wnd = @import("window.zig");
const Win = wnd.Win;
const gpa = std.heap.c_allocator;

pub const max_name = 60;

fn readFile() ?[]u8 {
    var pb: [600]u8 = undefined;
    const p = paths.presetsFile(&pb) orelse return null;
    return paths.readAll(gpa, p);
}

/// The saved presets, strings allocated from `a`.
pub fn list(a: std.mem.Allocator) []persist.PresetInfo {
    const text = readFile() orelse return &.{};
    defer gpa.free(text);
    return persist.listPresets(a, text);
}

/// "3 tabs · Claude · Kiro" for a row.
pub fn detail(buf: []u8, p: persist.PresetInfo) []const u8 {
    return std.fmt.bufPrint(buf, "{d} {s}{s}{s}{s}", .{
        p.tabs,
        if (p.tabs == 1) "tab" else "tabs",
        if (p.claude > 0) " \u{b7} Claude" else "",
        if (p.kiro > 0) " \u{b7} Kiro" else "",
        if (p.codex > 0) " \u{b7} Codex" else "",
    }) catch "";
}

/// Asks for a name, then stores the layout of `w`.
pub fn saveFlow(w: *Win) void {
    const initial: []const u8 = if (w.model.folder) |f| std.fs.path.basename(f) else "";
    overlay.prompt(w.ns, "Save workspace as preset", "Keeps the folder, groups, tab names, splits and the tabs that run an agent. A preset with the same name is replaced.", initial, @ptrFromInt(w.uid), nameChosen);
}

fn nameChosen(ctx: ?*anyopaque, text: ?[]const u8) void {
    const raw = text orelse return;
    const name = std.mem.trim(u8, raw, " \t\r\n");
    const w = wnd.byUid(@intFromPtr(ctx.?)) orelse return;
    if (name.len == 0 or name.len > max_name) return overlay.alert(w.ns, "Preset not saved", "Give the preset a name of 1 to 60 characters.");
    save(w, name) catch |e| {
        u.log("presets: save failed: {s}", .{@errorName(e)});
        overlay.alert(w.ns, "Preset not saved", "The presets file could not be written.");
    };
}

fn agentsOf(a: std.mem.Allocator, w: *Win) ![]persist.TabAgent {
    var out: std.ArrayList(persist.TabAgent) = .empty;
    var i: usize = 0;
    while (w.model.tabAtFlat(i)) |id| : (i += 1) {
        const e = manager.entryOfTab(w, id) orelse continue;
        const r = e.reading() orelse continue;
        try out.append(a, .{ .tab = id, .claude = r.provider == .claude, .codex = r.provider == .codex });
    }
    return out.items;
}

fn save(w: *Win, name: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const agents = try agentsOf(arena.allocator(), w);
    const old = readFile();
    defer if (old) |t| gpa.free(t);
    const bytes = try persist.savePreset(gpa, old orelse "", name, &w.model, agents);
    defer gpa.free(bytes);
    var pb: [600]u8 = undefined;
    const p = paths.presetsFile(&pb) orelse return error.NoPath;
    if (!paths.writeAll(p, bytes)) return error.WriteFailed;
}

/// Opens preset `name` in a new window and starts its agents. False when it is gone or unreadable.
pub fn open(name: []const u8) bool {
    const text = readFile() orelse return false;
    defer gpa.free(text);
    var opened = (persist.openPreset(gpa, text, name) catch return false) orelse return false;
    defer gpa.free(opened.agents);
    // Stacked a little off the last window, like a fresh one.
    const off: f64 = 28 * @as(f64, @floatFromInt(wnd.wins.items.len));
    opened.restored.meta.x += off;
    opened.restored.meta.y -= off;
    const w = wnd.open(opened.restored) catch |e| {
        u.log("presets: open failed: {s}", .{@errorName(e)});
        return false;
    };
    wnd.bringFront(w);
    for (opened.agents) |a| manager.startInTab(w, a.tab, if (a.codex) .codex else if (a.claude) .claude else .kiro);
    return true;
}
