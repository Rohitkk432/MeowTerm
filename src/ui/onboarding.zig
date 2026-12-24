//! The first run: one 560 by 440 window with five steps. Welcome (the app icon and a small playable story), the one permission that
//! matters, the agents on this Mac, a first tab, and three keys. Closing the window by any route writes the first-run flag file, so
//! it never comes back by itself; "Welcome to Agents..." in the menu opens it again.
//!
//! One window and one view are made on first use and kept. Everything is drawn; each control registers itself in `btns` while it is
//! drawn, and the mouse, the keyboard and VoiceOver all go through that list and `perform`. Nothing runs while the window sits idle:
//! the demo is at most three timed redraws, and the look for agents runs on a worker thread.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const a11y = @import("a11y.zig");
const calmrow = @import("../model/calmrow.zig");
const config = @import("../app/config.zig");
const draw = @import("draw.zig");
const fr = @import("../agent/firstrun.zig");
const firstrun_ui = @import("firstrun.zig");
const fsutil = @import("../agent/fsutil.zig");
const look = @import("look.zig");
const manager = @import("../agent/manager.zig");
const notify = @import("../app/notify.zig");
const onboard = @import("../agent/onboard.zig");
const overlay = @import("overlay.zig");
const paths = @import("../app/paths.zig");
const perms = @import("../app/perms.zig");
const runtime = @import("../ghostty/runtime.zig");
const tabdraw = @import("tabdraw.zig");
const theme = @import("theme.zig");
const tiles = @import("tiles.zig");
const welcome = @import("welcome.zig");
const wnd = @import("window.zig");
const zoom = @import("zoom.zig");

const gpa = std.heap.c_allocator;

const W: f64 = 560;
const H: f64 = 440;
const pad: f64 = 32;
const cw: f64 = W - 2 * pad;
const top: f64 = 52;
const foot_h: f64 = 60;
const radius = look.corner;

const Step = enum(u8) { hello, permission, agents, folder, keys };
const step_n = std.enums.values(Step).len;

var win: ?objc.Object = null;
var view: objc.Object = undefined;
var step: Step = .hello;
var found: fr.Found = .{};
var scanning = std.atomic.Value(bool).init(false);
var notif: perms.Status = .unknown;
var demo: onboard.Demo = .{};
/// Counts the demo's timers, so one that belongs to an earlier play does nothing.
var demo_gen: usize = 0;
/// The folders offered, and the one picked. `folders` point into `folder_buf`.
var folder_buf: [3][1024]u8 = undefined;
var folders: [3][]const u8 = undefined;
var folder_n: usize = 0;
var folder_i: usize = 0;
/// What the first tab starts: an agent, or a shell when null.
var start_with: ?onboard.Agent = null;
/// The person picked a line, a plain shell included.
var start_chosen = false;

const Act = union(enum) {
    none,
    next,
    back,
    skip,
    allow,
    look_again,
    agent_help: onboard.Agent,
    demo_tab: onboard.Agent,
    demo_answer,
    demo_again,
    folder: usize,
    choose_folder,
    start: ?onboard.Agent,
};
const Btn = struct { act: Act, r: u.Rect, label: []const u8, primary: bool = false, selected: bool = false };
var btns: [16]Btn = undefined;
var btn_n: usize = 0;
var hot: Act = .none;
var foc: ?usize = null;

fn same(a: Act, b: Act) bool {
    return std.meta.eql(a, b);
}

fn provider(a: onboard.Agent) manager.Provider {
    return switch (a) {
        .claude => .claude,
        .kiro => .kiro,
        .codex => .codex,
    };
}

fn has(a: onboard.Agent) bool {
    return switch (a) {
        .claude => found.claude,
        .kiro => found.kiro,
        .codex => found.codex,
    };
}

fn nameOf(a: onboard.Agent) []const u8 {
    return switch (a) {
        .claude => "Claude",
        .kiro => "Kiro",
        .codex => "Codex",
    };
}

// Entry points

/// At launch: shows the window once, when the first-run flag file does not exist. Not in test mode.
pub fn startAtLaunch() void {
    if (u.test_mode) return;
    var fb: [700]u8 = undefined;
    const p = paths.firstRunFile(&fb) orelse return;
    if (fsutil.exists(p)) return;
    begin(.launch);
}

/// "Welcome to Agents...", and the Review button of the permissions line in Settings.
pub fn show() void {
    begin(.asked);
}

const Why = enum { launch, asked, again };
const Scan = struct { why: Why, found: fr.Found = .{} };

/// The look for agents runs on a worker; the window opens (or draws again) when it is done.
fn begin(why: Why) void {
    if (scanning.swap(true, .acq_rel)) return;
    const j = gpa.create(Scan) catch return scanning.store(false, .release);
    j.* = .{ .why = why };
    const t = std.Thread.spawn(.{}, scanWorker, .{j}) catch {
        gpa.destroy(j);
        return scanning.store(false, .release);
    };
    t.detach();
}

fn scanWorker(j: *Scan) void {
    j.found = firstrun_ui.scan();
    u.onMain(j, scanned);
}

fn scanned(ctx: ?*anyopaque) callconv(.c) void {
    const j: *Scan = @ptrCast(@alignCast(ctx.?));
    const why = j.why;
    found = j.found;
    gpa.destroy(j);
    scanning.store(false, .release);
    for (std.enums.values(onboard.Agent)) |a| if (has(a)) manager.authRefresh(provider(a), why == .again);
    if (!start_chosen) start_with = firstAgent();
    if (why == .again) return redraw();
    if (why == .launch) {
        // Another dialog is open: the next launch shows it.
        if (wnd.current()) |w| if (overlay.isBlocking(w.ns)) return;
        // Written when the window first shows, so a quit with it open does not bring it back.
        markDone();
        followSystem();
    }
    present();
}

/// A new install follows the light or dark setting of macOS. A config that already says something about the theme is left alone.
fn followSystem() void {
    var pb: [700]u8 = undefined;
    const p = paths.meowtermConfig(&pb) orelse return;
    const old: []u8 = paths.readAll(gpa, p) orelse gpa.alloc(u8, 0) catch return;
    defer gpa.free(old);
    if (!onboard.untouchedTheme(old)) return;
    const fresh = config.setKey(gpa, old, "theme-mode", "system") catch return;
    defer gpa.free(fresh);
    paths.makeParents(p);
    if (paths.writeAll(p, fresh)) runtime.reload();
}

fn firstAgent() ?onboard.Agent {
    return for (std.enums.values(onboard.Agent)) |a| {
        if (has(a)) break a;
    } else null;
}

fn present() void {
    perms.on_change_welcome = refresh;
    perms.refreshNotifications();
    notif = perms.status(.notifications);
    start_with = firstAgent();
    start_chosen = false;
    loadFolders();
    if (win == null) make();
    rezoom();
    setStep(.hello);
    const w = win.?;
    w.msgSend(void, "center", .{});
    w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    if (!u.test_mode) u.activate();
}

/// Up to two recent folders, else the folder a new tab opens in.
fn loadFolders() void {
    folder_n = 0;
    folder_i = 0;
    for (welcome.recentFolders()) |f| if (folder_n < 2) addFolder(f);
    if (folder_n == 0) addFolder(runtime.defaultFolder() orelse fsutil.home());
}

/// Adds a folder to the list, or replaces the last one when the list is full, and returns where it went.
fn addFolder(path: []const u8) void {
    for (folders[0..folder_n], 0..) |f, i| if (std.mem.eql(u8, f, path)) {
        folder_i = i;
        return;
    };
    if (path.len > folder_buf[0].len) return;
    const i = @min(folder_n, folders.len - 1);
    @memcpy(folder_buf[i][0..path.len], path);
    folders[i] = folder_buf[i][0..path.len];
    folder_n = i + 1;
    folder_i = i;
}

fn setStep(s: Step) void {
    step = s;
    foc = null;
    hot = .none;
    demo_gen +%= 1;
    if (s == .hello) {
        demo = .{};
        demoTimer();
    }
    redraw();
    if (win != null) a11y.changed(view);
}

fn demoTimer() void {
    const n = demo.next() orelse return;
    demo_gen +%= 1;
    u.onMainAfter(n.ms, @ptrFromInt(demo_gen), demoTick);
}

fn demoTick(ctx: ?*anyopaque) callconv(.c) void {
    if (@intFromPtr(ctx) != demo_gen or !visible() or step != .hello) return;
    // The demo's buttons come before the others, so the ring would move to another one.
    foc = null;
    demo.phase = (demo.next() orelse return).phase;
    redraw();
    demoTimer();
}

// Drawing

fn rect(x: f64, y: f64, w: f64, h: f64) u.Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn add(b: Btn) bool {
    if (btn_n < btns.len) {
        btns[btn_n] = b;
        btn_n += 1;
    }
    return same(hot, b.act);
}

fn btnW(label: []const u8) f64 {
    return @ceil(draw.textWidth(label, look.font.body, .medium)) + 28;
}

/// A button with its right edge at `right`. Returns its left edge.
fn button(act: Act, label: []const u8, right: f64, cy: f64, h: f64, kind: enum { primary, normal, quiet }) f64 {
    const p = wnd.palette;
    const w = btnW(label);
    const r = rect(right - w, cy - h / 2, w, h);
    const over = add(.{ .act = act, .r = r, .label = label, .primary = kind == .primary });
    if (kind == .quiet) {
        if (over) draw.fillRound(r, radius, p.surface_hover, 1);
        draw.textMid(label, r.x + 14, cy, w, look.font.body, p.secondary, .medium);
    } else draw.button(r, label, look.font.body, radius, if (kind == .primary) .primary else .normal, over, p);
    return r.x;
}

fn drawRect(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = wnd.palette;
    btn_n = 0;
    draw.fillRect(rect(0, 0, W, H), p.surface, 1);
    switch (step) {
        .hello => drawHello(p),
        .permission => {
            head(p, "Get told when an agent waits", "One permission matters. The rest is asked only when needed.");
            drawPermission(p);
        },
        .agents => {
            head(p, "Your agents", "Found by looking for each command in your PATH.");
            drawAgents(p);
        },
        .folder => {
            head(p, "Open your first tab", "Pick a folder. The agent starts there.");
            drawFolder(p);
        },
        .keys => {
            head(p, "Three keys to remember", "They are also in the \u{2318}K palette.");
            drawKeys(p);
        },
    }
    drawFoot(p);
    if (foc) |f| if (f < btn_n) draw.focusRing(btns[f].r, radius, p) else {
        foc = null;
    };
}

fn head(p: theme.Palette, title: []const u8, sub: []const u8) void {
    draw.textMid(title, pad, top + 14, cw, 22, p.text, .semibold);
    draw.textMid(sub, pad, top + 42, cw, look.font.body, p.secondary, .regular);
}

const list_y: f64 = top + 66;
const row_h: f64 = 52;

/// The card a step's rows sit on, with the hairlines between them.
fn card(p: theme.Palette, rows: usize, h: f64) void {
    const r = rect(pad, list_y, cw, @as(f64, @floatFromInt(rows)) * h);
    draw.fillRound(r, radius + 2, p.surface_raised, 1);
    draw.strokeRound(r, radius + 2, p.text, look.alpha.border, look.stroke.hairline);
    for (1..rows) |i| draw.fillRect(rect(r.x + 14, r.y + @as(f64, @floatFromInt(i)) * h, r.w - 28, look.stroke.hairline), p.surface_raised.mix(look.alpha.border, p.text), 1);
}

fn rowRect(i: usize, h: f64) u.Rect {
    return rect(pad, list_y + @as(f64, @floatFromInt(i)) * h, cw, h);
}

fn two(p: theme.Palette, r: u.Rect, title: []const u8, note: []const u8) void {
    const cy = r.y + r.h / 2;
    draw.textMid(title, r.x + 48, cy - 9, r.w - 200, look.font.body, p.text, .medium);
    draw.textMid(note, r.x + 48, cy + 9, r.w - 180, look.font.label, p.secondary, .regular);
}

fn wordAt(s: []const u8, r: u.Rect, c: theme.Color) void {
    const w = draw.textWidth(s, look.font.label, .medium);
    draw.textMid(s, r.x + r.w - 14 - w, r.y + r.h / 2, w + 2, look.font.label, c, .medium);
}

const side_w: f64 = 196;
const demo_y: f64 = top + 66;
const demo_h: f64 = 212;

fn drawHello(p: theme.Palette) void {
    // The icon picture has a clear margin; this puts its edge on the text column.
    draw.appIcon(rect(pad - 5, top - 2, 60, 60));
    draw.textMid("Welcome to MeowTerm", pad + 66, top + 15, cw - 66, 22, p.text, .semibold);
    draw.textMid("See at a glance which coding agent needs you.", pad + 66, top + 40, cw - 66, look.font.body, p.secondary, .regular);
    const box = rect(pad, demo_y, cw, demo_h);
    draw.fillRound(box, radius + 2, p.sidebar, 1);
    draw.strokeRound(box, radius + 2, p.text, look.alpha.border, look.stroke.hairline);
    const titles = [_][]const u8{ "Fix the login bug", "Write the tests", "Plan the launch" };
    const where = [_][]const u8{ "website", "website", "launch" };
    const looks = tabdraw.Looks.of(&runtime.settings);
    for (std.enums.values(onboard.Agent), 0..) |a, i| {
        const r = rect(box.x + 8, box.y + 8 + @as(f64, @floatFromInt(i)) * (look.tab.two_h + 4), side_w - 16, look.tab.two_h);
        const over = add(.{ .act = .{ .demo_tab = a }, .r = r, .label = titles[i], .selected = demo.open == a });
        tabdraw.row(.{
            .title = titles[i],
            .rest = where[i],
            .tile = .{ .agent = switch (a) {
                .claude => .claude,
                .kiro => .kiro,
                .codex => .codex,
            } },
            .word = demo.word(a),
            .age = demo.age(a),
            .open = demo.open == a,
        }, .{ .rows = .two_lines, .state = looks.state, .needs = looks.needs }, r, p, 1, 0);
        if (over and demo.open != a) draw.strokeRound(r, radius + 2, p.text, look.alpha.border, look.stroke.hairline);
    }
    const t = rect(box.x + side_w, box.y + 8, box.w - side_w - 8, box.h - 16);
    draw.fillRound(t, radius, p.background, 1);
    var y = t.y + 20;
    switch (demo.open) {
        .kiro => {
            line(t, &y, "> Write tests for the login page", p.text);
            line(t, &y, "Reading login.ts", p.secondary);
            line(t, &y, "+ rejects a wrong password", p.success);
            line(t, &y, "+ keeps you signed in", p.success);
            line(t, &y, "Working\u{2026}", p.working);
        },
        .codex => {
            line(t, &y, "> Plan the launch", p.text);
            line(t, &y, "1. Record a short demo", p.secondary);
            line(t, &y, "2. Write the release notes", p.secondary);
            line(t, &y, "3. Ask five friends to try it", p.secondary);
        },
        .claude => {
            line(t, &y, "> Fix the login bug", p.text);
            line(t, &y, "The session ends too early.", p.secondary);
            switch (demo.phase) {
                .working => line(t, &y, "Working\u{2026}", p.working),
                .asks => {
                    y += 8;
                    draw.textMid("Edit session.ts?", t.x + 14, y, t.w - 28, look.font.body, p.text, .semibold);
                    y += 30;
                    const w = btnW("Yes");
                    _ = button(.demo_answer, "Yes", t.x + 14 + w, y, 30, .primary);
                    _ = button(.demo_answer, "Yes, always", t.x + 14 + w + 8 + btnW("Yes, always"), y, 30, .normal);
                },
                .carries_on => line(t, &y, "Editing session.ts\u{2026}", p.working),
                .finished => {
                    line(t, &y, "+ session lasts 30 days", p.success);
                    line(t, &y, "Fixed. Sign-in works again.", p.text);
                },
            }
        },
    }
    const cy = demo_y + demo_h + 20;
    draw.textMid(demo.caption(), pad, cy, cw - 110, look.font.body, p.secondary, .regular);
    if (demo.phase == .finished) _ = button(.demo_again, "Play again", pad + cw, cy, 28, .quiet);
}

fn line(t: u.Rect, y: *f64, s: []const u8, c: theme.Color) void {
    draw.textMid(s, t.x + 14, y.*, t.w - 22, 12, c, .code);
    y.* += 22;
}

fn drawPermission(p: theme.Palette) void {
    card(p, 3, row_h);
    const syms = [_][:0]const u8{ "bell", "folder", "lock" };
    const names = [_][]const u8{ "Notifications", "Desktop, Documents, Downloads", "Full Disk Access" };
    const notes = [_][]const u8{ "When an agent needs you or finishes", "macOS asks the first time a shell opens one", "Not needed for normal work" };
    for (0..3) |i| {
        const r = rowRect(i, row_h);
        draw.symbolAt(syms[i], r.x + 25, r.y + r.h / 2, 15, look.weight.regular, p.secondary, 1);
        two(p, r, names[i], notes[i]);
    }
    const r = rowRect(0, row_h);
    switch (notif) {
        .granted => wordAt("Allowed", r, p.success),
        .not_granted => _ = button(.allow, "Open System Settings", r.x + r.w - 12, r.y + r.h / 2, 28, .normal),
        else => _ = button(.allow, "Allow", r.x + r.w - 12, r.y + r.h / 2, 28, .primary),
    }
    wordAt("Later", rowRect(1, row_h), p.tertiary);
    wordAt("Optional", rowRect(2, row_h), p.tertiary);
}

fn agentNote(a: onboard.Agent) []const u8 {
    if (!has(a)) return "Not found";
    return switch (manager.authOf(provider(a)).status) {
        .signed_in => "Signed in",
        .signed_out => "Found, not signed in",
        .checking => "Checking\u{2026}",
        .unknown => "Found",
    };
}

fn drawAgents(p: theme.Palette) void {
    card(p, 3, row_h);
    for (std.enums.values(onboard.Agent), 0..) |a, i| {
        const r = rowRect(i, row_h);
        const cy = r.y + r.h / 2;
        tiles.agent(switch (a) {
            .claude => .claude,
            .kiro => .kiro,
            .codex => .codex,
        }, r.x + 25, cy, 26, true);
        two(p, r, nameOf(a), agentNote(a));
        if (!has(a)) {
            _ = button(.{ .agent_help = a }, "How to install", r.x + r.w - 12, cy, 28, .normal);
        } else switch (manager.authOf(provider(a)).status) {
            .signed_out => _ = button(.{ .agent_help = a }, "Sign in", r.x + r.w - 12, cy, 28, .normal),
            .checking => {},
            else => wordAt("Ready", r, p.success),
        }
    }
    draw.textMid("No agent? MeowTerm is a full terminal without one.", pad, list_y + 3 * row_h + 20, cw, look.font.label, p.secondary, .regular);
}

const folder_h: f64 = 40;

fn drawFolder(p: theme.Palette) void {
    card(p, folder_n + 1, folder_h);
    for (0..folder_n + 1) |i| {
        const r = rowRect(i, folder_h);
        const cy = r.y + r.h / 2;
        const last = i == folder_n;
        const picked = !last and i == folder_i;
        if (add(.{ .act = if (last) .choose_folder else .{ .folder = i }, .r = r, .label = if (last) "Choose another folder\u{2026}" else folders[i], .selected = picked }))
            draw.fillRound(rect(r.x + 4, r.y + 3, r.w - 8, r.h - 6), radius - 2, p.surface_hover, 1);
        draw.symbolAt(if (last) "magnifyingglass" else "folder", r.x + 25, cy, 14, look.weight.regular, p.secondary, 1);
        if (last) {
            draw.textMid("Choose another folder\u{2026}", r.x + 48, cy, r.w - 96, look.font.body, p.text, .regular);
        } else {
            var b: [1100]u8 = undefined;
            draw.textCut(welcome.abbreviated(&b, folders[i]), .middle, r.x + 48, cy, r.w - 96, look.font.body, p.text);
        }
        if (picked) draw.symbolAt("checkmark", r.x + r.w - 22, cy, 13, look.weight.semibold, p.accent, 1);
    }
    // Start with: only what is on this Mac, and always a plain shell.
    const cy = list_y + @as(f64, @floatFromInt(folder_n + 1)) * folder_h + 32;
    draw.textMid("Start with", pad, cy, 90, look.font.body, p.text, .regular);
    var x = pad + draw.textWidth("Start with", look.font.body, .regular) + 12;
    for ([_]?onboard.Agent{ .claude, .kiro, .codex, null }) |a| {
        if (a) |g| if (!has(g)) continue;
        const label = if (a) |g| nameOf(g) else "Just a shell";
        const w = btnW(label);
        const r = rect(x, cy - 15, w, 30);
        const on = std.meta.eql(start_with, a);
        const over = add(.{ .act = .{ .start = a }, .r = r, .label = label, .selected = on });
        if (on) draw.fillRound(r, radius, p.accent, 1) else draw.fillRound(r, radius, if (over) p.surface_hover else p.surface_raised, 1);
        if (!on) draw.strokeRound(r, radius, p.text, look.alpha.border, look.stroke.hairline);
        draw.textMid(label, x + 14, cy, w, look.font.body, if (on) p.accent_fg else p.text, .medium);
        x += w + 6;
    }
}

fn drawKeys(p: theme.Palette) void {
    card(p, 3, row_h);
    const names = [_][]const u8{ "Find anything", "Go to the agent that waits", "Resume a past chat" };
    const keys = [_][]const u8{ "\u{2318}K", "\u{21E7}\u{2318}U", "\u{21E7}\u{2318}H" };
    for (names, keys, 0..) |n, k, i| {
        const r = rowRect(i, row_h);
        const cy = r.y + r.h / 2;
        draw.textMid(n, r.x + 16, cy, r.w - 120, look.font.body, p.text, .medium);
        const w = draw.textWidth(k, 14, .medium) + 20;
        const kr = rect(r.x + r.w - 14 - w, cy - 14, w, 28);
        draw.fillRound(kr, 6, p.surface_hover, 1);
        draw.strokeRound(kr, 6, p.text, look.alpha.border, look.stroke.hairline);
        draw.textMid(k, kr.x + 10, cy, w, 14, p.text, .medium);
    }
}

fn drawFoot(p: theme.Palette) void {
    const y = H - foot_h;
    draw.fillRect(rect(0, y, W, look.stroke.hairline), p.surface.mix(look.alpha.border, p.text), 1);
    const cy = y + foot_h / 2;
    var x: f64 = 24;
    for (std.enums.values(Step)) |s| {
        const on = s == step;
        const w: f64 = if (on) 16 else 6;
        draw.fillRound(rect(x, cy - 3, w, 6), 3, if (on) p.accent else p.tertiary, if (on) 1 else 0.45);
        x += w + 6;
    }
    const left = button(.next, switch (step) {
        .hello => "Set up",
        .permission, .agents => "Continue",
        .folder => "Open tab",
        .keys => "Done",
    }, W - 24, cy, 32, .primary);
    switch (step) {
        .hello => _ = button(.skip, "Skip setup", left - 8, cy, 32, .quiet),
        .permission => if (notif != .granted) {
            _ = button(.next, "Not now", left - 8, cy, 32, .quiet);
        },
        .agents => _ = button(.look_again, if (scanning.load(.acquire)) "Looking\u{2026}" else "Look again", left - 8, cy, 32, .quiet),
        .folder => _ = button(.back, "Back", left - 8, cy, 32, .quiet),
        .keys => {},
    }
}

// What each control does

fn perform(act: Act) void {
    switch (act) {
        .none => return,
        .next => switch (step) {
            .hello => return setStep(.permission),
            .permission => return setStep(.agents),
            .agents => {
                firstrun_ui.enable(found);
                return setStep(.folder);
            },
            .folder => {
                openFirstTab();
                return setStep(.keys);
            },
            .keys => return close(),
        },
        .back => return setStep(@fromBackingInt(@backingInt(step) - 1)),
        .skip => return close(),
        .allow => perms.act(.notifications, notif),
        .look_again => begin(.again),
        .agent_help => |a| if (has(a)) {
            if (wnd.current()) |w| manager.openLoginTab(w, provider(a));
        } else openUrl(switch (a) {
            .claude => "https://code.claude.com/docs/en/setup",
            .kiro => "https://kiro.dev/docs/cli/",
            .codex => "https://developers.openai.com/codex/cli/",
        }),
        .demo_tab => |a| demo.open = a,
        .demo_answer => {
            foc = null;
            demo.answer();
            demoTimer();
        },
        .demo_again => {
            foc = null;
            demo = .{};
            demoTimer();
        },
        .folder => |i| folder_i = i,
        .choose_folder => chooseFolder(),
        .start => |a| {
            start_with = a;
            start_chosen = true;
        },
    }
    redraw();
}

fn openUrl(s: [:0]const u8) void {
    const url = u.cls("NSURL").msgSend(objc.Object, "URLWithString:", .{u.str(s).value});
    _ = u.cls("NSWorkspace").msgSend(objc.Object, "sharedWorkspace", .{}).msgSend(bool, "openURL:", .{url.value});
}

fn chooseFolder() void {
    const dlg = u.cls("NSOpenPanel").msgSend(objc.Object, "openPanel", .{});
    dlg.msgSend(void, "setCanChooseFiles:", .{false});
    dlg.msgSend(void, "setCanChooseDirectories:", .{true});
    dlg.msgSend(void, "setAllowsMultipleSelection:", .{false});
    dlg.msgSend(void, "setPrompt:", .{u.str("Choose").value});
    if (dlg.msgSend(i64, "runModal", .{}) != 1) return;
    const url = dlg.getProperty(u.Id, "URL");
    if (url != null) addFolder(u.utf8(u.obj(url).getProperty(objc.Object, "path")));
}

/// The first tab, behind this window, in the folder picked.
fn openFirstTab() void {
    if (folder_n == 0) return;
    const dir = folders[folder_i];
    if (wnd.current() == null) wnd.openFresh() catch return;
    const w = wnd.current() orelse return;
    wnd.recordRecent(dir);
    welcome.mark(.folder);
    if (start_with) |a| {
        _ = manager.startInNewTab(w, provider(a), dir, null) catch |e| u.log("first tab: {s}", .{@errorName(e)});
    } else {
        _ = w.model.newTab(.{ .cwd = dir, .focus = true, .where = .end }) catch |e| return u.log("first tab: {s}", .{@errorName(e)});
        wnd.changed(w);
    }
}

fn close() void {
    if (win) |w| w.msgSend(void, "performClose:", .{@as(?*anyopaque, null)});
}

// Mouse, keys, VoiceOver

fn yes(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn hitAt(self: u.Id, ev: u.Id) Act {
    const p = u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
    for (btns[0..btn_n]) |b| if (p.x >= b.r.x and p.x < b.r.x + b.r.w and p.y >= b.r.y and p.y < b.r.y + b.r.h) return b.act;
    return .none;
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(self, ev);
    if (same(h, hot)) return;
    hot = h;
    redraw();
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    foc = null;
    perform(hitAt(self, ev));
}

fn keyDown(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const e = u.obj(ev);
    switch (e.getProperty(u16, "keyCode")) {
        53 => close(),
        48 => if (btn_n > 0) {
            const back = e.getProperty(u64, "modifierFlags") & (1 << 17) != 0;
            foc = if (foc) |f| (if (back) (f + btn_n - 1) % btn_n else (f + 1) % btn_n) else if (back) btn_n - 1 else 0;
            redraw();
        },
        49 => if (foc) |f| perform(btns[f].act),
        // Return: the focused control, else the filled button at the bottom.
        36, 76 => perform(if (foc) |f| btns[f].act else .next),
        else => {},
    }
}

fn axPress(rest: []const u8) void {
    const i = std.fmt.parseInt(usize, rest, 10) catch return;
    if (i < btn_n) perform(btns[i].act);
}

fn axChildren(self: u.Id, _: u.Sel) callconv(.c) u.Id {
    var specs: [btns.len + 2]a11y.Spec = undefined;
    var ids: [btns.len][16]u8 = undefined;
    var nb: [96]u8 = undefined;
    const titles = [_][]const u8{ "Welcome to MeowTerm", "Get told when an agent waits", "Your agents", "Open your first tab", "Three keys to remember" };
    specs[0] = .{ .role = a11y.roles.text, .rect = rect(pad, top, cw, 52), .label = std.fmt.bufPrint(&nb, "{s}. Step {d} of {d}.", .{ titles[@backingInt(step)], @backingInt(step) + 1, step_n }) catch titles[@backingInt(step)] };
    var n: usize = 1;
    if (step == .hello) {
        specs[n] = .{ .role = a11y.roles.text, .rect = rect(pad, demo_y + demo_h + 8, cw - 110, 24), .label = demo.caption() };
        n += 1;
    }
    for (btns[0..btn_n], 0..) |b, i| {
        const tab: ?onboard.Agent = switch (b.act) {
            .demo_tab => |a| a,
            else => null,
        };
        specs[n] = .{
            .role = a11y.roles.button,
            .label = b.label,
            .rect = b.r,
            .selected = b.selected,
            .value = if (tab) |a| switch (demo.word(a)) {
                .needs_you => "Needs you",
                .working => "Working",
                .done => "Done",
                .none => "Idle",
            } else "",
            .ident = std.fmt.bufPrint(&ids[i], "first:{d}", .{i}) catch "",
        };
        n += 1;
    }
    return a11y.elements(u.obj(self), specs[0..n]);
}

fn visible() bool {
    const w = win orelse return false;
    return w.getProperty(bool, "isVisible");
}

fn redraw() void {
    if (win != null) view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// A permission or sign-in state changed: draw again when the window is on screen.
pub fn refresh() void {
    if (!visible()) return;
    notif = perms.status(.notifications);
    redraw();
}

/// The app came to the front (the user may have changed a permission in System Settings): read again, once.
pub fn activated() void {
    if (!visible()) return;
    perms.refreshNotifications();
    refresh();
}

pub fn rezoom() void {
    if (win) |w| zoom.fitWindow(w, W, H);
}

// Window

fn markDone() void {
    var fb: [700]u8 = undefined;
    const p = paths.firstRunFile(&fb) orelse return;
    paths.makeParents(p);
    if (!paths.writeAll(p, "1\n")) u.log("first run: flag not written", .{});
}

fn willClose(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    demo_gen +%= 1;
    perms.on_change_welcome = null;
    markDone();
}

fn make() void {
    a11y.registerPress("first:", axPress);
    const cls = u.defineClass("NSView", "MTOnboardView", null, .{
        .{ "isFlipped", yes },
        .{ "acceptsFirstResponder", yes },
        .{ "isAccessibilityElement", a11y.yes },
        .{ "accessibilityRole", a11y.roleGroup },
        .{ "accessibilityChildren", axChildren },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "keyDown:", keyDown },
        .{ "performKeyEquivalent:", u.closeOnCmdW },
    }, null);
    const dcls = u.defineClass("NSObject", "MTOnboardDelegate", null, .{.{ "windowWillClose:", willClose }}, null);
    const frame = rect(0, 0, W, H);
    const w = u.cls("NSWindow").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 | 2 | 4 | (1 << 15)), @as(u64, 2), false });
    w.msgSend(void, "setTitlebarAppearsTransparent:", .{true});
    w.msgSend(void, "setTitleVisibility:", .{@as(i64, 1)});
    w.msgSend(void, "setTitle:", .{u.str("Welcome to MeowTerm").value});
    w.msgSend(void, "setReleasedWhenClosed:", .{false});
    // The window keeps no reference to its delegate; this one lives as long as the app.
    w.msgSend(void, "setDelegate:", .{dcls.msgSend(objc.Object, "new", .{}).value});
    view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ rect(0, 0, 0, 0), @as(u64, 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    w.msgSend(void, "setContentView:", .{view.value});
    win = w;
    _ = w.msgSend(bool, "makeFirstResponder:", .{view.value});
}
