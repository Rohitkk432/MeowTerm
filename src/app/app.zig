const std = @import("std");
const u = @import("objc_util.zig");
const appicon = @import("../ui/appicon.zig");
const runtime = @import("../ghostty/runtime.zig");
const window = @import("../ui/window.zig");
const commands = @import("../ui/commands.zig");
const files = @import("../ui/files.zig");
const keys = @import("../ui/keys.zig");
const overlay = @import("../ui/overlay.zig");
const agents = @import("../agent/manager.zig");
const agents_state = @import("../agent/state.zig");
const settings_ui = @import("../ui/settings.zig");
const session = @import("../ui/session.zig");
const notify = @import("notify.zig");
const bridge = @import("../ipc/app_host.zig");
const welcome = @import("../ui/welcome.zig");
const updater = @import("updater.zig");
const quitconfirm = @import("../model/quitconfirm.zig");
const downloader = @import("downloader.zig");
const update_ui = @import("../ui/update_ui.zig");
const c = @import("ghostty_c");
const sys = @import("../ipc/sys.zig");
const objc = u.objc;
const applog = @import("log.zig");
const build_options = @import("build_options");

/// A folder to open once the app is up: `meowterm DIR`, a Dock drop, `open -a MeowTerm DIR`.
var initial_buf: [1024]u8 = undefined;
var initial_len: usize = 0;
var launched = false;

pub fn setInitialDir(dir: []const u8) void {
    if (dir.len == 0 or dir.len > initial_buf.len) return;
    @memcpy(initial_buf[0..dir.len], dir);
    initial_len = dir.len;
}

/// macOS switched between light and dark, or Increase Contrast was switched: the theme is written again and every window follows
/// (one reload, on the event itself; there is no timer).
fn observeAppearance() void {
    const cls = u.defineClass("NSObject", "MTAppearanceObserver", null, .{ .{ "appearanceChanged:", appearanceChanged }, .{ "contrastChanged:", contrastChanged } }, null);
    const obs = cls.msgSend(objc.Object, "new", .{});
    u.cls("NSDistributedNotificationCenter").msgSend(objc.Object, "defaultCenter", .{})
        .msgSend(void, "addObserver:selector:name:object:", .{ obs.value, objc.sel("appearanceChanged:").value, u.str("AppleInterfaceThemeChangedNotification").value, @as(?*anyopaque, null) });
    u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(objc.Object, "notificationCenter", .{})
        .msgSend(void, "addObserver:selector:name:object:", .{ obs.value, objc.sel("contrastChanged:").value, u.str("NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification").value, @as(?*anyopaque, null) });
}

fn appearanceChanged(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    if (runtime.followsSystem()) reloadSoon();
}

fn contrastChanged(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    reloadSoon();
}

fn reloadSoon() void {
    if (appearance_pending) return; // a burst of notifications reloads once
    appearance_pending = true;
    u.onMainAfter(250, null, appearanceReload);
}

var appearance_pending = false;

fn appearanceReload(_: ?*anyopaque) callconv(.c) void {
    appearance_pending = false;
    runtime.syncColorScheme();
    runtime.reload();
}

fn finishedLaunching(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    applog.verbose = runtime.settings.verbose_logging;
    applog.info("app", "start: MeowTerm {s} (build {s}){s}", .{ build_options.version, build_options.build_number, if (u.test_mode) " test-mode" else if (build_options.dev) " dev" else "" });
    notify.setup();
    observeAppearance();
    @import("../ui/quick.zig").apply();
    bridge.start();
    window.palette = runtime.themePalette();
    @import("../ui/look.zig").setLight(window.palette.is_light);
    var opened = false;
    if (if (runtime.settings.restore_session) session.read() else null) |restored| {
        defer std.heap.c_allocator.free(restored);
        for (restored) |r| {
            _ = window.open(r) catch |e| {
                u.log("restore window failed: {s}", .{@errorName(e)});
                continue;
            };
            opened = true;
        }
        u.log("session restored: {d} window(s)", .{restored.len});
    }
    const folder: ?[]const u8 = if (initial_len > 0) initial_buf[0..initial_len] else null;
    if (!opened and folder == null and runtime.settings.welcome_at_launch) {
        welcome.show();
        opened = true;
    }
    if (!opened and folder == null) window.openFresh() catch |e| {
        u.log("window open failed: {s}", .{@errorName(e)});
        std.process.exit(1);
    };
    launched = true;
    if (folder) |f| {
        _ = window.openFolder(f) catch |e| u.log("open folder failed: {s}", .{@errorName(e)});
        initial_len = 0;
    }
    runtime.setFocus(true);
    runtime.startWatching();
    refreshMenu();
    update_ui.install();
    updater.start();
    @import("../ui/firstrun.zig").start();
}

/// A folder dropped on the Dock icon, or `open -a MeowTerm DIR`. Before launch has finished it waits.
fn openFile(_: u.Id, _: u.Sel, _: u.Id, path: u.Id) callconv(.c) bool {
    const p = u.utf8(u.obj(path));
    var z: [1024:0]u8 = undefined;
    if (p.len == 0 or p.len >= z.len) return false;
    @memcpy(z[0..p.len], p);
    z[p.len] = 0;
    if (!sys.isDir(&z)) return false;
    if (!launched) {
        setInitialDir(p);
        return true;
    }
    _ = window.openFolder(p) catch |e| {
        u.log("open folder failed: {s}", .{@errorName(e)});
        return false;
    };
    return true;
}

/// M13: the Dock icon's menu: New Window and the Welcome window.
fn dockMenu(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) u.Id {
    const menu = u.cls("NSMenu").msgSend(objc.Object, "new", .{});
    item(menu, "New Window", .open_welcome, "", 0);
    item(menu, "New Terminal Window", .new_window, "", 0);
    return menu.value;
}

fn didBecomeActive(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    runtime.setFocus(true);
    // The system appearance may have changed while MeowTerm was in the background (A7).
    runtime.syncColorScheme();
    // The Permissions page reads the system again when the app comes to the front.
    @import("../ui/settings.zig").permissionsActivated();
    @import("../ui/onboarding.zig").activated();
    // A sign-in or a new account made in a tab or in System Settings shows without a restart.
    @import("../agent/manager.zig").rediscoverLogins(false);
}

fn isMeowItem(it: objc.Object) bool {
    const sel = it.getProperty(u.Sel, "action");
    return sel != null and std.mem.eql(u8, std.mem.span(u.objc.c.sel_getName(sel)), "mtMenu:");
}

/// Menu key equivalents follow the key table, so a rebound key does not keep its old shortcut
/// in the menu (a menu item would take the old key after the table let it go).
fn refreshItems(menu: objc.Object) void {
    const items = menu.getProperty(objc.Object, "itemArray");
    const n = items.msgSend(u64, "count", .{});
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        const it = items.msgSend(objc.Object, "objectAtIndex:", .{i});
        const sub = it.getProperty(u.Id, "submenu");
        if (sub != null) {
            refreshItems(u.obj(sub));
            continue;
        }
        if (!isMeowItem(it)) continue;
        const act = commands.fromCode(@intCast(it.getProperty(i64, "tag"))) orelse continue;
        if (act == .new_tab) {
            const tr = keys.triggerFor(act);
            u.log("menu: New Tab key equivalent = {s} mods={x}", .{ if (tr) |x| x.key() else "(none)", if (tr) |x| x.mods else 0 });
        }
        if (keys.triggerFor(act)) |t| {
            var kb: [9]u8 = @splat(0);
            @memcpy(kb[0..t.len], t.key());
            if (t.mods & keys.MOD_SHIFT != 0 and t.len == 1) kb[0] = keys.shifted(kb[0]);
            it.msgSend(void, "setKeyEquivalent:", .{u.str(kb[0..t.len :0]).value});
            it.msgSend(void, "setKeyEquivalentModifierMask:", .{t.mods});
        } else {
            it.msgSend(void, "setKeyEquivalent:", .{u.str("").value});
            it.msgSend(void, "setKeyEquivalentModifierMask:", .{@as(u64, 0)});
        }
    }
}

fn onReload() void {
    applog.verbose = runtime.settings.verbose_logging;
    @import("../ui/quick.zig").apply();
    refreshMenu();
    appicon.apply();
    @import("../ipc/remote.zig").sync();
}

pub fn refreshMenu() void {
    if (auto_save_item) |it| it.msgSend(void, "setState:", .{@as(i64, if (runtime.settings.auto_save) 1 else 0)});
    const bar = u.app().getProperty(u.Id, "mainMenu");
    if (bar != null) refreshItems(u.obj(bar));
}

fn didResignActive(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    runtime.setFocus(false);
}

fn lastWindowClosed(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) bool {
    return true;
}

/// Quit asks first when any terminal has work running or an agent is working (B9, A14). The question
/// is drawn inside the window, so this answers "cancel" and terminates again when the user says yes.
fn shouldTerminate(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) i64 {
    if (window.quitting) return 1;
    // Restart now (an update) was clicked in the banner and, with agents working, confirmed there.
    const by_update = updater.takeQuitConfirmed();
    const after = after_prompts;
    after_prompts = false;
    // 1. MeowTerm's own question, first; 2. the Save prompts for unsaved files (R5); 3. the quit.
    if (quitconfirm.needed(.{ .setting_on = runtime.settings.quit_confirm, .confirmed_by_update = by_update, .after_prompts = after })) {
        const w = window.current() orelse {
            window.beginQuit();
            return 1;
        };
        if (!confirm_open) {
            confirm_open = true;
            askQuit(w);
        }
        return 0;
    }
    if (files.guardQuit(quitAfterFiles)) return 0;
    const agent_work = if (by_update) 0 else agents.workingCount();
    // With the question on, it has just been answered: no second question about running work.
    const busy = !by_update and !runtime.settings.quit_confirm and (agent_work > 0 or switch (runtime.settings.close_confirm) {
        .ghostty => if (runtime.app) |a| c.ghostty_app_needs_confirm_quit(a) else false,
        .always => true,
        .never => false,
    });
    if (!busy) {
        window.beginQuit();
        return 1;
    }
    const w = window.current() orelse {
        window.beginQuit();
        return 1;
    };
    var bb: [900]u8 = undefined;
    const body = commands.workBody(&bb, null, true);
    overlay.ask(w.ns, .{ .title = "Quit MeowTerm?", .body = if (body.len > 0) body else "Work is still running. Quitting stops it.", .buttons = &.{} }, "Keep open", "Quit", true, null, quitConfirmed, null);
    return 0;
}

/// Set once the quit question was answered Quit: the next pass skips it and goes on to the Save prompts.
var after_prompts = false;
var confirm_open = false;

/// "Quit MeowTerm?" in the window's own dialog, with what would end and a "Don't ask again" box.
fn askQuit(w: *window.Win) void {
    var unsaved: usize = 0;
    for (window.wins.items) |x| {
        var dirty: std.ArrayList(@import("../model/workspace.zig").Id) = .empty;
        defer dirty.deinit(std.heap.c_allocator);
        files.dirtyAll(x, &dirty);
        unsaved += dirty.items.len;
    }
    var wb: [900]u8 = undefined;
    const work = commands.workBody(&wb, null, true);
    var bb: [1000]u8 = undefined;
    const body = quitconfirm.body(&bb, work, unsaved);
    overlay.dialog(w.ns, .{
        .title = "Quit MeowTerm?",
        .body = body,
        .buttons = &.{ .{ .label = "Keep open" }, .{ .label = "Quit", .role = if (work.len > 0) .danger else .default } },
        .checkbox = "Don't ask again",
    }, null, quitAnswered);
}

fn quitAnswered(_: ?*anyopaque, button: usize, text: []const u8) void {
    confirm_open = false;
    if (button != 1) return;
    if (std.mem.eql(u8, text, "apply")) settings_ui.commit("quit-confirm", "false");
    after_prompts = true;
    u.app().msgSend(void, "terminate:", .{@as(?*anyopaque, null)});
}

fn quitAfterFiles(_: ?*anyopaque) void {
    files.quit_ok = true;
    after_prompts = true;
    u.app().msgSend(void, "terminate:", .{@as(?*anyopaque, null)});
}

fn quitConfirmed(_: ?*anyopaque) void {
    window.beginQuit();
    u.app().msgSend(void, "terminate:", .{@as(?*anyopaque, null)});
}

fn willTerminate(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    applog.info("app", "quit", .{});
    bridge.stop();
    downloader.shutdown();
    @import("../ipc/remote.zig").tsShutdown();
    // A staged update swaps in after this process has gone; the swap also reopens the app when a relaunch was asked for.
    if (!updater.afterQuit(commands.relaunch_pending)) commands.afterQuit();
}

/// File > Open Recent: the items are rebuilt each time the menu opens.
fn recentMenuUpdate(_: u.Id, _: u.Sel, menu: u.Id) callconv(.c) void {
    const m = u.obj(menu);
    m.msgSend(void, "removeAllItems", .{});
    const delegate = u.app().getProperty(u.Id, "delegate");
    const folders = welcome.recentFolders();
    for (folders[0..@min(folders.len, 10)]) |f| {
        var tb: [300]u8 = undefined;
        const base = std.fs.path.basename(f);
        const title = std.fmt.bufPrintSentinel(&tb, "{s}", .{if (base.len > 0) base else f}, 0) catch continue;
        const it = u.cls("NSMenuItem").msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithTitle:action:keyEquivalent:", .{ u.str(title).value, objc.sel("mtOpenRecent:").value, u.str("").value });
        it.msgSend(void, "setTarget:", .{delegate});
        it.msgSend(void, "setRepresentedObject:", .{u.strn(f).value});
        it.msgSend(void, "setToolTip:", .{u.strn(f).value});
        m.msgSend(void, "addItem:", .{it.value});
    }
    if (folders.len == 0) {
        const none = u.cls("NSMenuItem").msgSend(objc.Object, "alloc", .{})
            .msgSend(objc.Object, "initWithTitle:action:keyEquivalent:", .{ u.str("No Recent Folders").value, @as(?*anyopaque, null), u.str("").value });
        none.msgSend(void, "setEnabled:", .{false});
        m.msgSend(void, "addItem:", .{none.value});
        return;
    }
    separator(m);
    const clear = u.cls("NSMenuItem").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithTitle:action:keyEquivalent:", .{ u.str("Clear Menu").value, objc.sel("mtClearRecents:").value, u.str("").value });
    clear.msgSend(void, "setTarget:", .{delegate});
    m.msgSend(void, "addItem:", .{clear.value});
}

fn openRecent(_: u.Id, _: u.Sel, sender: u.Id) callconv(.c) void {
    const rep = u.obj(sender).getProperty(u.Id, "representedObject");
    if (rep == null) return;
    const p = u.utf8(u.obj(rep));
    _ = window.openFolder(p) catch |e| u.log("open recent failed: {s}", .{@errorName(e)});
}

fn clearRecents(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    window.clearRecents();
}

const awake_titles = [_][:0]const u8{ "While Agents Work", "Always", "For 1 Hour", "For 4 Hours" };
const awake_modes = [_]agents_state.AwakeMode{ .agents, .always, .hour1, .hour4 };
const tag_vertical_tabs: i64 = 90001;
const tag_awake_mode: i64 = 90010;

fn toggleVerticalTabs(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    settings_ui.commit("vertical-tabs", if (runtime.settings.vertical_tabs) "false" else "true");
}

fn showAbout(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    settings_ui.show(.about);
}

fn pickAwakeMode(_: u.Id, _: u.Sel, sender: u.Id) callconv(.c) void {
    const i: usize = @intCast(u.obj(sender).getProperty(i64, "tag") - tag_awake_mode);
    if (i < awake_modes.len) settings_ui.commit("agent-stay-awake", agents_state.awakeName(awake_modes[i]));
}

/// Checkmarks that follow the state: Vertical Tabs, Stay Awake and the mode in force. Everything stays enabled.
fn validateItem(_: u.Id, _: u.Sel, item_id: u.Id) callconv(.c) bool {
    const it = u.obj(item_id);
    const tag = it.getProperty(i64, "tag");
    const on: ?bool = if (tag == tag_vertical_tabs)
        runtime.settings.vertical_tabs
    else if (tag >= tag_awake_mode and tag < tag_awake_mode + awake_modes.len)
        agents.awakeMode() == awake_modes[@intCast(tag - tag_awake_mode)]
    else if (isMeowItem(it) and tag == @as(i64, @intCast(commands.code(.stay_awake))))
        agents.awakeMode() != .off
    else
        null;
    if (on) |v| it.msgSend(void, "setState:", .{@as(i64, if (v) 1 else 0)});
    if (isMeowItem(it)) if (commands.fromCode(@intCast(@max(tag, 0)))) |a| switch (a) {
        .shift_lines_right, .shift_lines_left, .select_line, .delete_lines, .move_lines_up, .move_lines_down, .copy_lines_up, .copy_lines_down, .toggle_wrap => {
            const w = window.current() orelse return false;
            return files.editorInFront(w);
        },
        else => {},
    };
    return true;
}

fn menuCommand(_: u.Id, _: u.Sel, sender: u.Id) callconv(.c) void {
    const tag = u.obj(sender).getProperty(i64, "tag");
    if (commands.fromCode(@intCast(tag))) |a| commands.run(a);
}

fn item(menu: objc.Object, title: [:0]const u8, action: ?keys.Action, key: [:0]const u8, mods: u64) void {
    _ = itemRef(menu, title, action, key, mods);
}

/// A menu item whose action is the responder chain's (undo, find, cut): the text view answers it.
fn chain(menu: objc.Object, title: [:0]const u8, selector: [:0]const u8, key: [:0]const u8, mods: u64, tag: i64) void {
    const it = u.cls("NSMenuItem").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithTitle:action:keyEquivalent:", .{ u.str(title).value, objc.sel(selector).value, u.str(key).value });
    if (mods != 0) it.msgSend(void, "setKeyEquivalentModifierMask:", .{mods});
    if (tag != 0) it.msgSend(void, "setTag:", .{tag});
    menu.msgSend(void, "addItem:", .{it.value});
}

var auto_save_item: ?objc.Object = null;

fn itemRef(menu: objc.Object, title: [:0]const u8, action: ?keys.Action, key: [:0]const u8, mods: u64) objc.Object {
    const it = u.cls("NSMenuItem").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithTitle:action:keyEquivalent:", .{ u.str(title).value, objc.sel("mtMenu:").value, u.str(key).value });
    if (mods != 0) it.msgSend(void, "setKeyEquivalentModifierMask:", .{mods});
    if (action) |a| it.msgSend(void, "setTag:", .{@as(i64, @intCast(commands.code(a)))});
    menu.msgSend(void, "addItem:", .{it.value});
    return it;
}

fn system(menu: objc.Object, title: [:0]const u8, action: [:0]const u8, key: [:0]const u8) void {
    const it = u.cls("NSMenuItem").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithTitle:action:keyEquivalent:", .{ u.str(title).value, objc.sel(action).value, u.str(key).value });
    menu.msgSend(void, "addItem:", .{it.value});
}

fn separator(menu: objc.Object) void {
    menu.msgSend(void, "addItem:", .{u.cls("NSMenuItem").msgSend(objc.Object, "separatorItem", .{}).value});
}

fn submenu(bar: objc.Object, title: [:0]const u8) objc.Object {
    const holder = u.cls("NSMenuItem").msgSend(objc.Object, "new", .{});
    const menu = u.cls("NSMenu").msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithTitle:", .{u.str(title).value});
    holder.msgSend(void, "setSubmenu:", .{menu.value});
    bar.msgSend(void, "addItem:", .{holder.value});
    return menu;
}

fn buildMenu(nsapp: objc.Object) void {
    const cmd = keys.MOD_CMD;
    const shift = keys.MOD_SHIFT;
    const alt = keys.MOD_ALT;
    const ctrl = keys.MOD_CTRL;
    const bar = u.cls("NSMenu").msgSend(objc.Object, "new", .{});
    const app_menu = submenu(bar, "MeowTerm");
    // The items SwiftUI adds to a the reference design app's menus: About, Hide Others, Show All.
    chain(app_menu, "About MeowTerm", "mtAbout:", "", 0, 0);
    item(app_menu, "Check for Updates\u{2026}", .check_updates, "", 0);
    separator(app_menu);
    system(app_menu, "Hide MeowTerm", "hide:", "h");
    chain(app_menu, "Hide Others", "hideOtherApplications:", "h", cmd | alt, 0);
    system(app_menu, "Show All", "unhideAllApplications:", "");
    system(app_menu, "Quit MeowTerm", "terminate:", "q");
    item(app_menu, "Settings…", .open_settings, ",", cmd | keys.MOD_ALT);
    item(app_menu, "Reload Configuration", .reload_config, "<", cmd | shift);
    // the reference design `StayAwakeCommands` (StayAwakeButton.swift:63-76): the toggle, checked while on, and its modes.
    separator(app_menu);
    item(app_menu, "Stay Awake", .stay_awake, "a", cmd | alt);
    const awake_menu = submenu(app_menu, "Stay Awake Mode");
    for (awake_titles, 0..) |t, i| chain(awake_menu, t, "mtAwakeMode:", "", 0, tag_awake_mode + @as(i64, @intCast(i)));
    const file = submenu(bar, "File");
    item(file, "New Tab", .new_tab, "t", cmd);
    item(file, "New Window", .open_welcome, "1", cmd | alt);
    item(file, "New Terminal Window", .new_window, "n", cmd);
    item(file, "Open Folder…", .open_folder, "o", cmd);
    const recent = submenu(file, "Open Recent");
    recent.msgSend(void, "setDelegate:", .{nsapp.getProperty(u.Id, "delegate")});
    item(file, "Close Tab", .close_pane, "w", cmd);
    // With no closed tab left it brings back the last closed window, as the reference design's item does.
    item(file, "Reopen Closed Tab", .reopen_tab, "T", cmd | shift);
    item(file, "Go to Waiting Agent", .jump_waiting, "U", cmd | shift);
    item(file, "Agents Inbox", .open_agents_inbox, "u", cmd | alt);
    item(file, "Usage\u{2026}", .open_usage, "", 0);
    item(file, "Welcome to Agents…", .open_agent_welcome, "", 0);
    item(file, "Close Idle Agents…", .close_idle_agents, "", 0);
    item(file, "Save Workspace as Preset…", .save_preset, "", 0);
    item(file, "Close Window", .close_window, "W", cmd | shift);
    separator(file);
    item(file, "Show Next Tab", .next_tab, "\t", ctrl);
    item(file, "Show Previous Tab", .prev_tab, "\t", ctrl | shift);
    item(file, "Move Tab Left", .move_tab_up, "", 0);
    item(file, "Move Tab Right", .move_tab_down, "", 0);
    const go = submenu(file, "Go to Tab");
    var i: u8 = 1;
    while (i <= 9) : (i += 1) {
        var tb: [16:0]u8 = undefined;
        var kb: [2:0]u8 = undefined;
        const title = std.fmt.bufPrintSentinel(&tb, "Tab {d}", .{i}, 0) catch continue;
        const key = std.fmt.bufPrintSentinel(&kb, "{d}", .{i}, 0) catch continue;
        item(go, title, .{ .goto_tab = i }, key, cmd);
    }
    separator(file);
    item(file, "Rename Tab…", .rename_tab, "R", cmd | shift);
    item(file, "Pin or Unpin Tab", .toggle_pin, "p", cmd | alt);
    item(file, "Notifications", .open_notifications, "", 0);
    // the reference design has no key for New Group: ⇧⌘G is Find Previous.
    item(file, "New Group", .new_group, "", 0);
    separator(file);
    item(file, "Save", .save, "s", cmd);
    item(file, "Save All", .save_all, "s", cmd | alt);
    auto_save_item = itemRef(file, "Auto Save", .toggle_auto_save, "", 0);
    auto_save_item.?.msgSend(void, "setState:", .{@as(i64, if (runtime.settings.auto_save) 1 else 0)});
    const edit = submenu(bar, "Edit");
    chain(edit, "Undo", "undo:", "z", cmd, 0);
    chain(edit, "Redo", "redo:", "Z", cmd | shift, 0);
    separator(edit);
    chain(edit, "Cut", "cut:", "x", cmd, 0);
    system(edit, "Copy", "copy:", "c");
    system(edit, "Paste", "paste:", "v");
    system(edit, "Delete", "delete:", "");
    system(edit, "Select All", "selectAll:", "a");
    separator(edit);
    item(edit, "Send Selection to Agent\u{2026}", .send_selection, "\r", cmd | shift);
    separator(edit);
    chain(edit, "Emoji & Symbols", "orderFrontCharacterPalette:", " ", cmd | ctrl, 0);
    separator(edit);
    // The find bar is MeowTerm's own: the menu reaches it through actions.
    const find = submenu(edit, "Find");
    item(find, "Find…", .find_open, "f", cmd);
    item(find, "Replace…", .find_replace, "f", cmd | alt);
    item(find, "Find Next", .find_next, "g", cmd);
    item(find, "Find Previous", .find_prev, "G", cmd | shift);
    item(find, "Use Selection for Find", .find_selection, "e", cmd);
    item(edit, "Toggle Comment", .toggle_comment, "/", cmd);
    // the reference design `CodeEditor.shortcut`: the line commands. They are on only with a text editor in front (`validateItem`).
    item(edit, "Shift Lines Right", .shift_lines_right, "]", cmd);
    item(edit, "Shift Lines Left", .shift_lines_left, "[", cmd);
    item(edit, "Select Line", .select_line, "l", cmd);
    item(edit, "Delete Lines", .delete_lines, "K", cmd | shift);
    item(edit, "Move Lines Up", .move_lines_up, "\u{F700}", alt);
    item(edit, "Move Lines Down", .move_lines_down, "\u{F701}", alt);
    item(edit, "Copy Lines Up", .copy_lines_up, "\u{F700}", alt | shift);
    item(edit, "Copy Lines Down", .copy_lines_down, "\u{F701}", alt | shift);
    item(edit, "Toggle Word Wrap", .toggle_wrap, "z", alt);
    separator(edit);
    item(edit, "Command Palette…", .command_palette, "k", cmd);
    item(edit, "Go to File…", .quick_open, "p", cmd);
    item(edit, "Go to Line…", .go_to_line, "g", ctrl);
    item(edit, "Fold", .fold_region, "[", cmd | alt);
    item(edit, "Unfold", .unfold_region, "]", cmd | alt);
    const view = submenu(bar, "View");
    // the reference design `VerticalTabsCommand`: a toggle in the View menu, checked while the sidebar holds the tabs.
    chain(view, "Vertical Tabs", "mtVerticalTabs:", "", 0, tag_vertical_tabs);
    chain(view, "Enter Full Screen", "toggleFullScreen:", "f", cmd | ctrl, 0);
    separator(view);
    item(view, "Toggle Sidebar", .toggle_sidebar, "\\", cmd);
    item(view, "Show Tabs as Icons", .collapse_sidebar, "b", cmd);
    item(view, "Focus Sidebar", .focus_sidebar, "e", cmd | alt);
    item(view, "Focus Terminal", .focus_pane, "", 0);
    separator(view);
    item(view, "Zoom In", .zoom_in, "=", cmd);
    item(view, "Zoom Out", .zoom_out, "-", cmd);
    item(view, "Actual Size", .zoom_reset, "0", cmd);
    separator(view);
    item(view, "History", .history_toggle, "H", cmd | shift);
    const agent = submenu(bar, "Agent");
    item(agent, "Stop", .stop_agent, ".", cmd);
    item(agent, "Reload Tab", .reload_agent, "r", cmd);
    const board = submenu(bar, "Board");
    item(board, "New Board", .new_board, "B", cmd | shift);
    separator(board);
    item(board, "Split Tile Right", .split_tile_right, "\\", cmd | alt);
    item(board, "Split Tile Down", .split_tile_down, "|", cmd | alt | shift);
    item(board, "Zoom Tile", .zoom_tile, "\r", cmd | shift);
    item(board, "Move Tile to Its Own Tab", .tile_to_tab, "t", cmd | alt);
    separator(board);
    item(board, "Focus Tile Above", .focus_tile_up, "\u{F700}", cmd | alt);
    item(board, "Focus Tile Below", .focus_tile_down, "\u{F701}", cmd | alt);
    item(board, "Focus Tile Left", .focus_tile_left, "\u{F702}", cmd | alt);
    item(board, "Focus Tile Right", .focus_tile_right, "\u{F703}", cmd | alt);
    separator(board);
    item(board, "Swap with Tile Above", .swap_tile_up, "\u{F700}", cmd | alt | shift);
    item(board, "Swap with Tile Below", .swap_tile_down, "\u{F701}", cmd | alt | shift);
    item(board, "Swap with Tile on the Left", .swap_tile_left, "\u{F702}", cmd | alt | shift);
    item(board, "Swap with Tile on the Right", .swap_tile_right, "\u{F703}", cmd | alt | shift);
    separator(board);
    item(board, "Tile Bigger", .density_up, "=", ctrl | cmd);
    item(board, "Tile Smaller", .density_down, "-", ctrl | cmd);
    item(board, "Undo Layout", .board_undo, "", 0);
    item(board, "Redo Layout", .board_redo, "", 0);
    const term = submenu(bar, "Terminal");
    item(term, "Show / Hide Terminal", .toggle_panel, "`", ctrl);
    item(term, "New Terminal", .new_panel_shell, "~", ctrl | shift);
    item(term, "Rename Terminal…", .rename_panel_shell, "", 0);
    separator(term);
    item(term, "Resize Panes", .resize_mode, "r", cmd | alt);
    item(term, "Jump to Previous Prompt", .prompt_prev, "", 0);
    item(term, "Jump to Next Prompt", .prompt_next, "", 0);
    const win = submenu(bar, "Window");
    system(win, "Minimize", "performMiniaturize:", "m");
    chain(win, "Zoom", "performZoom:", "", 0, 0);
    separator(win);
    chain(win, "Bring All to Front", "arrangeInFront:", "", 0, 0);
    separator(win);
    nsapp.msgSend(void, "setMainMenu:", .{bar.value});
    nsapp.msgSend(void, "setWindowsMenu:", .{win.value});
}

pub fn run() !void {
    try runtime.init();
    const nsapp = u.app();
    _ = nsapp.msgSend(bool, "setActivationPolicy:", .{@as(i64, 0)});
    const class = u.defineClass("NSObject", "MTAppDelegate", null, .{
        .{ "applicationDidFinishLaunching:", finishedLaunching },
        .{ "applicationDidBecomeActive:", didBecomeActive },
        .{ "application:openFile:", openFile },
        .{ "applicationDockMenu:", dockMenu },
        .{ "applicationDidResignActive:", didResignActive },
        .{ "applicationShouldTerminateAfterLastWindowClosed:", lastWindowClosed },
        .{ "applicationShouldTerminate:", shouldTerminate },
        .{ "applicationWillTerminate:", willTerminate },
        .{ "menuNeedsUpdate:", recentMenuUpdate },
        .{ "mtOpenRecent:", openRecent },
        .{ "mtClearRecents:", clearRecents },
        .{ "mtMenu:", menuCommand },
        .{ "mtVerticalTabs:", toggleVerticalTabs },
        .{ "mtAbout:", showAbout },
        .{ "mtAwakeMode:", pickAwakeMode },
        .{ "validateMenuItem:", validateItem },
    }, null);
    const delegate = class.msgSend(objc.Object, "new", .{});
    nsapp.msgSend(void, "setDelegate:", .{delegate.value});
    appicon.apply();
    runtime.on_reload = onReload;
    buildMenu(nsapp);
    agents.start();
    agents.checkInstalled();
    @import("../ipc/remote.zig").sync();
    u.activate();
    nsapp.msgSend(void, "run", .{});
}
