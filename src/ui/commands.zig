//! Everything the user or Ghostty can ask of the tab model: key table, menu, sidebar, Ghostty
//! actions. Each command changes the model, then calls `window.changed`, which makes the
//! surfaces, the layout, the sidebar, the focus and the session file follow the model.
const std = @import("std");
const gc = @import("ghostty_c");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const window = @import("window.zig");
const Win = window.Win;
const sidebar = @import("sidebar.zig");
const keys = @import("keys.zig");
const overlay = @import("overlay.zig");
const agentbar = @import("agentbar.zig");
const agents = @import("../agent/manager.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const runtime = @import("../ghostty/runtime.zig");
const settings = @import("settings.zig");
const zoom = @import("zoom.zig");
const welcome = @import("welcome.zig");
const panes = @import("../model/panes.zig");
const notify = @import("../app/notify.zig");
const panel = @import("panel.zig");
const files = @import("files.zig");
const palette = @import("palette.zig");
const notifications = @import("notifications.zig");
const agentsinbox = @import("agentsinbox.zig");
const sendsel = @import("sendsel.zig");
const presets = @import("presets.zig");
const boardui = @import("boardui.zig");
const state_mod = @import("../agent/state.zig");
const closewords = @import("../model/closewords.zig");
const procinfo = @import("../agent/procinfo.zig");
const fsutil = @import("../agent/fsutil.zig");
const tabtip = @import("../model/tabtip.zig");
const bridge = @import("../ipc/app_host.zig");
const Surface = surface_view.Surface;
const cmdchip = @import("../model/cmdchip.zig");
const gpa = std.heap.c_allocator;

// Posting: structural commands run after the current event or callback returns.

pub const Kind = enum { new_tab, new_window, close_tab, split, goto_split, goto_tab, exited };
const Req = struct { kind: Kind, surface: *Surface, n: i32 };

pub fn defer_(kind: Kind, s: *Surface, n: i32) void {
    const r = gpa.create(Req) catch return;
    r.* = .{ .kind = kind, .surface = s, .n = n };
    u.onMain(r, runReq);
}

fn runReq(ctx: ?*anyopaque) callconv(.c) void {
    const r: *Req = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(r);
    if (!surface_view.isLive(r.surface)) return;
    const w = window.winOf(r.surface) orelse return;
    switch (r.kind) {
        .new_tab => newTab(w),
        .new_window => newWindow(),
        .close_tab => if (w.model.tabOfPane(r.surface.pane)) |t| closeTabUser(w, t),
        // 0 right, 1 down, 2 left, 3 up
        .split => splitPane(w, r.surface, if (r.n == 0 or r.n == 2) .horizontal else .vertical, r.n >= 2),
        .goto_split => gotoSplit(w, r.n),
        .goto_tab => switch (r.n) {
            -1 => cycle(w, -1),
            -2 => cycle(w, 1),
            -3 => gotoNumber(w, 9),
            else => gotoNumber(w, @intCast(@max(r.n, 1))),
        },
        .exited => closeExited(w, r.surface),
    }
}

pub fn code(a: keys.Action) usize {
    const tag: usize = @backingInt(std.meta.activeTag(a));
    const arg: usize = switch (a) {
        .goto_tab => |n| n,
        else => 0,
    };
    return arg << 8 | tag;
}

pub fn fromCode(c: usize) ?keys.Action {
    inline for (comptime std.meta.fieldNames(keys.Action), 0..) |name, i| {
        if (c & 0xff == i) {
            if (@FieldType(keys.Action, name) == void) return @unionInit(keys.Action, name, {});
            return @unionInit(keys.Action, name, @intCast(c >> 8));
        }
    }
    return null;
}

/// The shortcut of an action as menus and the palette show it, "" for none. Ghostty owns the split keys, so theirs come from
/// its configuration and follow the user's own `keybind` lines.
pub fn shortcutOf(a: keys.Action, buf: []u8) []const u8 {
    if (keys.triggerFor(a)) |t| return keys.formatTrigger(t, buf);
    const name: []const u8 = switch (a) {
        .split_right => "new_split:right",
        .split_down => "new_split:down",
        else => return "",
    };
    const t = gc.ghostty_config_trigger(runtime.config, name.ptr, name.len);
    if (t.tag != gc.GHOSTTY_TRIGGER_UNICODE or t.key.unicode == 0) return "";
    var kb: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(std.math.cast(u21, t.key.unicode) orelse return "", &kb) catch return "";
    var mods: u64 = 0;
    const m: c_uint = @intCast(t.mods);
    if (m & gc.GHOSTTY_MODS_SHIFT != 0) mods |= keys.MOD_SHIFT;
    if (m & gc.GHOSTTY_MODS_CTRL != 0) mods |= keys.MOD_CTRL;
    if (m & gc.GHOSTTY_MODS_ALT != 0) mods |= keys.MOD_ALT;
    if (m & gc.GHOSTTY_MODS_SUPER != 0) mods |= keys.MOD_CMD;
    return keys.formatTrigger(keys.Trigger.make(mods, kb[0..n]), buf);
}

pub fn postReload() void {
    post(.reload_config);
}

pub fn post(a: keys.Action) void {
    u.onMain(@ptrFromInt(code(a) + 1), runPosted);
}

fn runPosted(ctx: ?*anyopaque) callconv(.c) void {
    if (fromCode(@intFromPtr(ctx.?) - 1)) |a| run(a);
}

/// The key table and the menu land here. Acts on the key window.
pub fn run(a: keys.Action) void {
    const w = window.current() orelse return;
    switch (a) {
        .quit => u.app().msgSend(void, "terminate:", .{@as(?*anyopaque, null)}),
        // From the palette; a terminal takes these keys itself. The view with the keyboard answers.
        .copy, .paste => _ = u.app().msgSend(bool, "sendAction:to:from:", .{ objc.sel(if (a == .copy) "copy:" else "paste:").value, @as(?*anyopaque, null), @as(?*anyopaque, null) }),
        .new_tab => newTab(w),
        .close_pane => if (w.activePane()) |p| closePaneUser(w, p),
        .reopen_tab => reopen(w),
        .new_window => newWindow(),
        .close_window => w.ns.msgSend(void, "performClose:", .{@as(?*anyopaque, null)}),
        .next_tab => cycle(w, 1),
        .prev_tab => cycle(w, -1),
        .goto_tab => |n| gotoNumber(w, n),
        .move_tab_up => moveBy(w, -1),
        .move_tab_down => moveBy(w, 1),
        .toggle_sidebar => toggleSidebar(w),
        .collapse_sidebar => toggleCollapsed(w),
        .rename_tab => if (w.model.active != 0) sidebar.beginRenameTab(w, w.model.active),
        .new_group => if (w.model.active != 0) newGroupAround(w, w.model.active),
        .close_tab => if (w.model.active != 0) closeTabUser(w, w.model.active),
        .open_themes => settings.show(.appearance),
        .open_settings => settings.show(null),
        // With an image in front the zoom keys zoom the picture, as the reference design's viewer takes them.
        .zoom_in => if (!files.imageKey(w, .in)) zoom.step(1),
        .zoom_out => if (!files.imageKey(w, .out)) zoom.step(-1),
        .zoom_reset => if (!files.imageKey(w, .fit)) zoom.reset(),
        .open_welcome => welcome.show(),
        .history_toggle => agentbar.openHistory(w),
        .stop_agent => if (agents.entryOfActive(w)) |e| agents.stop(e),
        // Cmd+R reloads a file tab; with a terminal in front it goes on reloading the agent (R5).
        .reload_agent => if (!files.reloadActive(w)) if (agents.entryOfActive(w)) |e| agents.reload(e),
        .stay_awake => agents.cycleAwake(),
        .jump_waiting => jumpToWaiting(w),
        .close_idle_agents => closeIdleAgents(w),
        .command_palette => palette.show(w),
        .toggle_pin => togglePin(w, w.model.active),
        .open_notifications => notifications.toggle(w),
        .open_agents_inbox => agentsinbox.toggle(w),
        .open_usage => if (agents.slotAt(0)) |sl| @import("usageui.zig").show(w, sl),
        .open_agent_welcome => @import("firstrun.zig").reopen(),
        .send_selection => sendsel.showForActive(w),
        .save_preset => presets.saveFlow(w),
        .check_updates => @import("update_ui.zig").checkFromMenu(),
        .reload_config => runtime.reload(),
        .resize_mode => @import("keymode.zig").toggle(w),
        .prompt_prev => promptJump(w, "jump_to_prompt:-1"),
        .prompt_next => promptJump(w, "jump_to_prompt:1"),
        .mute_tab => if (w.model.active != 0 and runtime.settings.tab_mute) {
            _ = notifications.toggleMute(w, w.model.active);
        },
        .install_agent_skill => @import("skillui.zig").show(w),
        .focus_sidebar => sidebar.focusSidebar(w),
        .focus_pane => window.focusPane(w),
        .open_folder => openFolderDialog(),
        .toggle_panel => panel.toggle(w),
        .new_panel_shell => panel.newShell(w),
        .rename_panel_shell => panel.renameActive(w),
        .quick_open => files.quickOpen(w),
        .go_to_line => files.goToLine(w),
        .save => files.saveActive(w),
        .save_all => files.saveAll(w),
        .toggle_auto_save => files.toggleAutoSave(),
        .toggle_comment => files.toggleComment(w),
        .toggle_source => files.toggleSource(w),
        .split_right, .split_down => if (w.activePane()) |pn| if (w.surfaces.get(pn)) |s| splitPane(w, s, if (a == .split_right) .horizontal else .vertical, false),
        .new_board => boardui.newBoard(w),
        .split_tile_right => boardui.splitActive(w, .horizontal),
        .split_tile_down => boardui.splitActive(w, .vertical),
        .zoom_tile => boardui.zoomActive(w),
        .tile_to_tab => boardui.detachActive(w),
        .focus_tile_up => gotoSplit(w, goto_up),
        .focus_tile_down => gotoSplit(w, goto_down),
        .focus_tile_left => gotoSplit(w, goto_left),
        .focus_tile_right => gotoSplit(w, goto_right),
        .find_open => files.findOpen(w, false),
        .find_replace => files.findOpen(w, true),
        .find_next => files.findStep(w, 1),
        .find_prev => files.findStep(w, -1),
        .find_selection => files.findSelection(w),
        .board_undo => boardui.undo(w, false),
        .board_redo => boardui.undo(w, true),
        .density_up => if (w.activePane()) |pn| if (boardui.nextDensity(w, pn, true)) |d| boardui.stepDensityOf(w, w.model.active, pn, d),
        .density_down => if (w.activePane()) |pn| if (boardui.nextDensity(w, pn, false)) |d| boardui.stepDensityOf(w, w.model.active, pn, d),
        .swap_tile_up => boardui.swapActive(w, .up),
        .swap_tile_down => boardui.swapActive(w, .down),
        .swap_tile_left => boardui.swapActive(w, .left),
        .swap_tile_right => boardui.swapActive(w, .right),
        .boundary_up => boardui.moveBoundary(w, .up, false),
        .boundary_down => boardui.moveBoundary(w, .down, false),
        .boundary_left => boardui.moveBoundary(w, .left, false),
        .boundary_right => boardui.moveBoundary(w, .right, false),
        .section_boundary_up => boardui.moveBoundary(w, .up, true),
        .section_boundary_down => boardui.moveBoundary(w, .down, true),
        .section_boundary_left => boardui.moveBoundary(w, .left, true),
        .section_boundary_right => boardui.moveBoundary(w, .right, true),
        .fold_region => files.foldCaret(w, true),
        .unfold_region => files.foldCaret(w, false),
        .shift_lines_right, .shift_lines_left, .select_line, .delete_lines, .move_lines_up, .move_lines_down, .copy_lines_up, .copy_lines_down, .toggle_wrap => files.editorCommand(w, a),
        .none => {},
    }
}

// Tabs and panes

pub fn newTab(w: *Win) void {
    const cfg = &runtime.settings;
    // A folder window always starts its tabs in its folder (R1). Else the default folder (a setting)
    // wins over "same folder".
    const cwd = if (w.model.folder) |f| f else if (runtime.defaultFolder()) |d| d else if (cfg.new_tab_cwd == .inherit and w.model.active != 0) w.model.activeCwd(w.model.active) else null;
    const where: @FieldType(ws.NewOpts, "where") = if (cfg.new_tab_position == .after_current) .after_active else .end;
    _ = w.model.newTab(.{ .cwd = cwd, .where = where }) catch |e| return fail("new tab", e);
    window.changed(w);
}

pub fn newTabInGroup(w: *Win, gid: ws.Id) void {
    _ = w.model.newTab(.{ .group = gid }) catch |e| return fail("new tab in group", e);
    window.changed(w);
}

pub fn newWindow() void {
    window.openFresh() catch |e| fail("new window", e);
}

/// `before` puts the new pane left of or above the focused one.
pub fn splitPane(w: *Win, s: *Surface, dir: ws.Dir, before: bool) void {
    const tab = w.model.tabOfPane(s.pane) orelse return;
    const cwd = if (w.model.paneRef(s.pane)) |p| p.cwd else null;
    _ = w.model.splitPaneAt(tab, s.pane, dir, cwd, before) catch |e| return fail("split", e);
    window.changed(w);
}

/// `step` is -1 or 1 for previous and next, or one of the `goto_*` codes for a direction.
pub const goto_up: i32 = 10;
pub const goto_down: i32 = 11;
pub const goto_left: i32 = 12;
pub const goto_right: i32 = 13;

/// Round 2, 3m-A: Ghostty's own `jump_to_prompt` binding action, run on the active terminal. It needs the shell integration
/// Ghostty injects; without it the action finds no prompt mark and nothing moves.
fn promptJump(w: *Win, action: []const u8) void {
    const pane = w.activePane() orelse return;
    const s = w.surfaces.get(pane) orelse return;
    s.perform(action);
}

pub fn gotoSplit(w: *Win, step: i32) void {
    const t = w.model.tab(w.model.active) orelse return;
    const side: ?panes.Side = switch (step) {
        goto_up => .up,
        goto_down => .down,
        goto_left => .left,
        goto_right => .right,
        else => null,
    };
    const next = if (side) |sd| blk: {
        const found = t.panes.directional(t.active_pane, sd) catch return;
        break :blk found orelse return u.log("goto_split {s}: no pane there from pane {d}", .{ @tagName(sd), t.active_pane });
    } else t.panes.neighbor(t.active_pane, step) catch return;
    u.log("goto_split {s}: pane {d} to {d}", .{ if (side) |sd| @tagName(sd) else "step", t.active_pane, next });
    w.model.setActivePane(t.id, next);
    window.changed(w);
}

pub fn selectTab(w: *Win, id: ws.Id) void {
    w.model.select(id);
    window.changed(w);
}

fn afterClose(w: *Win, r: ws.CloseResult) void {
    if (r.window_empty) window.closeEmpty(w) else window.changed(w);
}

/// What closes: one pane, or a list of tabs (one tab, a group, or every tab but one).
const CloseReq = struct {
    uid: u64,
    pane: ws.Id = 0,
    tabs: []ws.Id = &.{},
    /// The group the tabs came from, for the title of the question; 0 is none.
    group: ws.Id = 0,

    fn free(req: *CloseReq) void {
        gpa.free(req.tabs);
        gpa.destroy(req);
    }
};

fn leavesOf(w: *Win, req: *const CloseReq, out: *std.ArrayList(ws.Id)) void {
    if (req.pane != 0) out.append(gpa, req.pane) catch {};
    for (req.tabs) |id| if (w.model.tab(id)) |t| t.panes.leaves(out) catch {};
}

/// What closing `panes_` would interrupt. The texts live in `a`. An idle agent has nothing to lose, so it is not listed.
pub fn workIn(w: *Win, panes_: []const ws.Id, a: std.mem.Allocator, out: *std.ArrayList(closewords.Work)) void {
    for (panes_) |pane| {
        const title = a.dupe(u8, if (w.model.tabOfPane(pane)) |t| w.model.displayTitle(t) else "Terminal") catch return;
        if (agents.closeInfoPane(w, pane)) |ci| {
            if (ci.state == .idle) continue;
            if (state_mod.closeNeedsAsk(ci.state)) {
                out.append(a, .{ .kind = if (ci.state == .working) .working else .waiting, .who = state_mod.nameOf(ci.provider), .secs = ci.secs, .title = title, .reopens = ci.resumable }) catch {};
                continue;
            }
        }
        const s = w.surfaces.get(pane) orelse continue;
        if (!s.needsConfirm()) continue;
        const line = a.alloc(u8, 60) catch return;
        const cmd = procinfo.commandLine(s.foregroundPid(), line);
        const cwd = if (w.model.paneRef(pane)) |p| p.cwd orelse "" else "";
        const fb = a.alloc(u8, cwd.len + 1) catch return;
        out.append(a, .{ .kind = if (cmd == null) .shell else .command, .who = cmd orelse "", .title = title, .folder = tabtip.tildePath(fb, cwd, fsutil.home()) }) catch {};
    }
}

/// What quitting, or closing the whole window, would interrupt; "" when nothing runs. `only` limits it to one window.
pub fn workBody(buf: []u8, only: ?*Win, quit: bool) []const u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    var work: std.ArrayList(closewords.Work) = .empty;
    for (window.wins.items) |w| {
        if (only) |o| if (o != w) continue;
        var ids: std.ArrayList(ws.Id) = .empty;
        var it = w.surfaces.keyIterator();
        while (it.next()) |k| ids.append(arena.allocator(), k.*) catch {};
        workIn(w, ids.items, arena.allocator(), &work);
    }
    return closewords.body(buf, work.items, quit);
}

/// Cmd+W: the focused pane, or the tab when it is the last pane. Asks first when work runs or a file has edits that are not
/// saved.
pub fn closePaneUser(w: *Win, pane: ws.Id) void {
    const req = gpa.create(CloseReq) catch return;
    req.* = .{ .uid = w.uid, .pane = pane };
    startClose(w, req);
}

pub fn closeTabUser(w: *Win, id: ws.Id) void {
    closeTabsUser(w, &.{id});
}

/// Closes a list of tabs with one question for all of them: first about files that are not saved, then about the agents and
/// commands that would stop. "Close others" and "Close group" use it.
pub fn closeTabsUser(w: *Win, ids: []const ws.Id) void {
    closeList(w, ids, 0);
}

pub fn closeGroupUser(w: *Win, gid: ws.Id) void {
    var tabs: std.ArrayList(ws.Id) = .empty;
    defer tabs.deinit(gpa);
    w.model.groupTabIds(gid, &tabs) catch return;
    closeList(w, tabs.items, gid);
}

fn closeList(w: *Win, ids: []const ws.Id, group: ws.Id) void {
    if (ids.len == 0) return;
    const req = gpa.create(CloseReq) catch return;
    req.* = .{ .uid = w.uid, .group = group, .tabs = gpa.dupe(ws.Id, ids) catch return gpa.destroy(req) };
    startClose(w, req);
}

/// Files with edits not saved are asked about first (Save, Don't Save, Cancel); `askWork` goes on after the answer.
fn startClose(w: *Win, req: *CloseReq) void {
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    leavesOf(w, req, &leaves);
    if (!files.guard(w, leaves.items, req, askWork, closeDeclined)) askWork(req);
}

fn askWork(ctx: ?*anyopaque) void {
    const req: *CloseReq = @ptrCast(@alignCast(ctx.?));
    const w = window.byUid(req.uid) orelse return req.free();
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var leaves: std.ArrayList(ws.Id) = .empty;
    defer leaves.deinit(gpa);
    leavesOf(w, req, &leaves);
    var work: std.ArrayList(closewords.Work) = .empty;
    workIn(w, leaves.items, a, &work);
    if (work.items.len == 0) return closeConfirmed(req);
    const plain = work.items.len == 1 and work.items[0].kind != .working and work.items[0].kind != .waiting;
    const title = (if (req.group != 0)
        std.fmt.allocPrint(a, "Close the group \u{201C}{s}\u{201D}?", .{if (w.model.group(req.group)) |g| g.name else ""})
    else if (req.tabs.len > 1)
        std.fmt.allocPrint(a, "Close {d} tabs?", .{req.tabs.len})
    else if (plain)
        a.dupe(u8, "Close this terminal?")
    else
        std.fmt.allocPrint(a, "Close \u{201C}{s}\u{201D}?", .{work.items[0].title})) catch "Close?";
    var bb: [900]u8 = undefined;
    // One terminal of a list is still named by its tab, because the title does not say which one it is.
    const one = req.group == 0 and req.tabs.len <= 1;
    const body = closewords.body(&bb, work.items, false);
    const text = if (one or work.items.len > 1) body else std.fmt.allocPrint(a, "\u{201C}{s}\u{201D}: {s}", .{ work.items[0].title, body }) catch body;
    overlay.ask(w.ns, .{ .title = title, .body = text, .buttons = &.{} }, "Keep open", closewords.action(work.items), true, req, closeConfirmed, closeDeclined);
}

fn closeDeclined(ctx: ?*anyopaque) void {
    @as(*CloseReq, @ptrCast(@alignCast(ctx.?))).free();
}

fn closeConfirmed(ctx: ?*anyopaque) void {
    const req: *CloseReq = @ptrCast(@alignCast(ctx.?));
    defer req.free();
    const w = window.byUid(req.uid) orelse return;
    var last: ?ws.CloseResult = null;
    if (req.pane != 0) last = w.model.closePane(req.pane, true) catch |e| return fail("close pane", e);
    // A tab that went by itself while the question was open is skipped.
    for (req.tabs) |id| if (w.model.tab(id) != null) {
        last = w.model.closeTab(id, true) catch |e| {
            fail("close tab", e);
            break;
        };
    };
    if (last) |r| afterClose(w, r);
}

/// Pins the tab, or unpins it when it is pinned (⌥⌘P and the tab menu).
pub fn togglePin(w: *Win, id: ws.Id) void {
    const t = w.model.tab(id) orelse return;
    w.model.setPinned(id, !t.pinned) catch |e| return fail("pin tab", e);
    window.changed(w);
}

/// ⇧⌘U: the tab whose agent has waited longest for you.
pub fn jumpToWaiting(w: *Win) void {
    if (agents.waiting(w).oldest) |id| selectTab(w, id);
}

const IdleReq = struct { uid: u64, n: usize, tabs: [overlay.max_keeps]ws.Id };

/// Close Idle Agents: lists the agents idle past the Settings limit (2 hours when dimming is off), each with a Keep box. Nothing
/// closes by itself; the tabs left unticked close when Close is chosen.
pub fn closeIdleAgents(w: *Win) void {
    const set = state_mod.idleDimSecs(runtime.settings.agent_idle_dim);
    const limit: i64 = if (set > 0) set else 2 * 3600;
    var found: [overlay.max_keeps]agents.IdleAgent = undefined;
    const n = agents.idleAgents(w, limit, &found);
    var eb: [12]u8 = undefined;
    var hb: [96]u8 = undefined;
    const over = std.fmt.bufPrint(&hb, "idle for {s} or more", .{state_mod.elapsedText(&eb, limit)}) catch "idle";
    if (n == 0) {
        var bb: [160]u8 = undefined;
        return overlay.alert(w.ns, "No idle agents", std.fmt.bufPrint(&bb, "No agent in this window has been {s}.", .{over}) catch "");
    }
    const req = gpa.create(IdleReq) catch return;
    req.* = .{ .uid = w.uid, .n = n, .tabs = undefined };
    var lines: [overlay.max_keeps][]const u8 = undefined;
    var lb: [overlay.max_keeps][160]u8 = undefined;
    for (found[0..n], 0..) |f, i| {
        req.tabs[i] = f.tab;
        var tb: [12]u8 = undefined;
        lines[i] = std.fmt.bufPrint(&lb[i], "{s} · {s}", .{ w.model.displayTitle(f.tab), state_mod.elapsedText(&tb, f.secs) }) catch "";
    }
    var bb: [200]u8 = undefined;
    const body = std.fmt.bufPrint(&bb, "{d} agent{s} {s}. Tick Keep on any you want to leave open.", .{ n, if (n == 1) "" else "s", over }) catch "";
    overlay.dialog(w.ns, .{ .title = "Close idle agents", .body = body, .list = lines[0..n], .keep_list = true, .buttons = &.{ .{ .label = "Keep all" }, .{ .label = "Close agents", .role = .danger } } }, req, idleAnswer);
}

fn idleAnswer(ctx: ?*anyopaque, button: usize, kept: []const u8) void {
    const req: *IdleReq = @ptrCast(@alignCast(ctx.?));
    defer gpa.destroy(req);
    if (button != 1) return;
    const w = window.byUid(req.uid) orelse return;
    var i: usize = 0;
    while (i < req.n) : (i += 1) {
        var key: [8]u8 = undefined;
        const k = std.fmt.bufPrint(&key, "{d},", .{i}) catch continue;
        if (keptHas(kept, k)) continue;
        // closeTabUser asks about unsaved files first; the agent is idle, so it adds no question of its own.
        if (w.model.tab(req.tabs[i]) != null) closeTabUser(w, req.tabs[i]);
    }
}

/// True when `kept` ("0,2,") holds the whole number `k` ("2,"): not as the tail of "12,".
fn keptHas(kept: []const u8, k: []const u8) bool {
    var it = std.mem.splitScalar(u8, kept, ',');
    const want = k[0 .. k.len - 1];
    while (it.next()) |x| if (std.mem.eql(u8, x, want)) return true;
    return false;
}

test "kept line numbers match whole numbers" {
    try std.testing.expect(keptHas("0,2,", "2,"));
    try std.testing.expect(!keptHas("12,", "2,"));
    try std.testing.expect(!keptHas("", "0,"));
}

/// The shell exited by itself: the tab closes and is not remembered (X2).
fn closeExited(w: *Win, s: *Surface) void {
    if (w.model.panelShell(s.pane) != null) return panel.removeShell(w, s.pane);
    afterClose(w, w.model.closePane(s.pane, false) catch |e| return fail("close exited", e));
}

pub fn reopen(w: *Win) void {
    const made = w.model.reopen() catch |e| return fail("reopen", e);
    // No closed tab left: the last closed window comes back instead (W6).
    if (made == null) return window.reopenWindow();
    window.changed(w);
}

/// Cmd+O: pick a folder; its window opens or comes to the front (R1).
pub fn openFolderDialog() void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{false});
    dlg.msgSend(void, "setCanChooseDirectories:", .{true});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    dlg.msgSend(void, "setPrompt:", .{u.str("Open").value});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url == null) return;
    const path = u.utf8(u.obj(url).getProperty(objc.Object, "path"));
    _ = window.openFolder(path) catch |e| fail("open folder", e);
}

pub fn cycle(w: *Win, step: i32) void {
    if (sidebar.arranged(w)) return sidebar.stepRow(w, step);
    if (w.model.cycle(step) catch null) |id| selectTab(w, id);
}

pub fn gotoNumber(w: *Win, n: u8) void {
    if (if (sidebar.arranged(w)) sidebar.shownTab(w, n) else w.model.gotoNumber(n) catch null) |id| selectTab(w, id);
}

pub fn moveBy(w: *Win, step: i32) void {
    if (w.model.active == 0) return;
    w.model.moveBy(w.model.active, step) catch |e| return fail("move tab", e);
    window.changed(w);
}

pub fn newGroupAround(w: *Win, tab: ws.Id) void {
    const gid = w.model.groupTab(tab) catch |e| return fail("new group", e);
    window.changed(w);
    sidebar.beginRenameGroup(w, gid);
}

pub fn toggleSidebar(w: *Win) void {
    // With "Vertical tabs" off the tabs are in the title row and there is no sidebar to hide.
    if (!runtime.settings.vertical_tabs) return;
    w.sidebar_visible = !w.sidebar_visible;
    window.applySidebar(w);
    window.changed(w);
}

pub fn toggleCollapsed(w: *Win) void {
    if (!runtime.settings.vertical_tabs) return;
    w.collapsed = !w.collapsed;
    w.sidebar_visible = true;
    window.applySidebar(w);
    window.changed(w);
}

/// Bell, notification or finished command in a pane: a background tab gets a badge, and a
/// background tab or an inactive app gets the sound and the Dock bounce (N1, N2).
pub fn activity(s: *Surface, kind: notify.Kind) void {
    const w = window.winOf(s) orelse return;
    // A panel shell is on screen while the panel shows it; it has no tab and no badge.
    const in_panel = w.model.panelShell(s.pane) != null;
    const background_tab = if (in_panel) !(w.model.panel.visible and w.model.panel.active == s.pane) else w.model.tabOfPane(s.pane) != w.model.active;
    switch (kind) {
        .bell => bridge.bell(w, s),
        .notification => bridge.notification(w, s),
        .finished, .command, .approval => {},
    }
    if (w.model.noteActivity(s.pane)) {
        u.log("badge: tab {d} has activity", .{s.tab});
        window.chrome(w);
    }
    // A command that ended in a tab you were not looking at is an event for the bell.
    if (kind == .finished and background_tab and !in_panel) if (w.model.tabOfPane(s.pane)) |tab| notifications.record(.finished, w, tab, "Command finished");
    const muted_tab = if (w.model.tabOfPane(s.pane)) |t| notifications.isMuted(w, t) else false;
    // Agents report their own end (agent/manager.zig); this one is always a shell command.
    if (!muted_tab) notify.alert(if (kind == .finished) .command else kind, background_tab);
}

/// A command ended in a pane (Ghostty's COMMAND_FINISHED, from shell integration).
pub fn finished(s: *Surface, exit_code: i64, duration_ns: u64) void {
    const w = window.winOf(s) orelse return;
    bridge.commandFinished(w, s, exit_code, duration_ns);
    activity(s, .finished);
    // The tab's listening ports may have changed with the command.
    if (w.model.tabOfPane(s.pane) == w.model.active) @import("../agent/ports.zig").refresh(w);
    // Round 2, 3s-A: the exit chip on the row of a tab you are not looking at, and a banner after a long run.
    const tab = w.model.tabOfPane(s.pane) orelse return;
    if (tab == w.model.active or w.model.panelShell(s.pane) != null) return;
    const secs = duration_ns / std.time.ns_per_s;
    if (runtime.settings.command_chip) {
        notifications.chips.put(.{ .win = w.uid, .tab = tab, .exit = exit_code, .secs = secs });
        sidebar.redraw(w);
    }
    if (cmdchip.wantsBanner(secs, runtime.settings.command_banner_secs) and !notifications.isMuted(w, tab)) {
        var tb: [48]u8 = undefined;
        notify.post(w.model.displayTitle(tab), cmdchip.text(&tb, exit_code, secs), .{ .win = w.uid, .tab = tab, .pane = s.pane });
    }
}

fn fail(what: []const u8, e: anyerror) void {
    u.log("command failed: {s}: {s}", .{ what, @errorName(e) });
}

// Relaunch (Settings > Text > Restart): quit now, open the app again after the quit.

pub var relaunch_pending = false;

pub fn relaunch() void {
    relaunch_pending = true;
    u.app().msgSend(void, "terminate:", .{@as(?*anyopaque, null)});
}

/// From applicationWillTerminate: starts the delayed `open -n` when a relaunch was asked for.
pub fn afterQuit() void {
    if (!relaunch_pending) return;
    const bundle = u.cls("NSBundle").msgSend(objc.Object, "mainBundle", .{}).msgSend(objc.Object, "bundlePath", .{});
    const line = (@import("../model/settings.zig").relaunchLine(std.heap.c_allocator, u.utf8(bundle)) catch null) orelse return;
    defer std.heap.c_allocator.free(line);
    const z = std.heap.c_allocator.dupeSentinel(u8, line, 0) catch return;
    defer std.heap.c_allocator.free(z);
    _ = system(z.ptr);
}

extern "c" fn system(cmd: [*:0]const u8) c_int;
