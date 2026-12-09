//! The one-card Welcome (W1) with a permissions checklist asked once up front (W2), the Full Disk Access guide panel
//! (W3, ui/grantpanel.zig), the Midnight ink palette (W4), a staggered entrance (W5), agents with toggles and sign-in
//! status (W6), and a finish card with three things to try (W8). Setting `welcome-card` off keeps the older agents dialog
//! (ui/firstrun.zig). The pure parts (entrance timing, health line, grant plan) are in agent/onboard.zig.
//!
//! One window and one view are made on first use and kept for reuse (as ui/welcome.zig does); everything else is drawn,
//! so there is no view to free per step. Closing the window by any route writes the first-run flag file, like the dialog.
//!
//! Performance: the card is static after its entrance. The entrance is a chain of 16 ms redraws that lasts about 0.7 s
//! (`onboard.entranceDone`) and stops by itself, stops when the window hides, and does not start under Reduce Motion.
//! Nothing runs while the window sits idle. The agent scan and the folder questions run on worker threads.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const look = @import("look.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const wnd = @import("window.zig");
const overlay = @import("overlay.zig");
const perms = @import("../app/perms.zig");
const notify = @import("../app/notify.zig");
const paths = @import("../app/paths.zig");
const fsutil = @import("../agent/fsutil.zig");
const manager = @import("../agent/manager.zig");
const fr = @import("../agent/firstrun.zig");
const onboard = @import("../agent/onboard.zig");
const runtime = @import("../ghostty/runtime.zig");
const zoom = @import("zoom.zig");
const grantpanel = @import("grantpanel.zig");
const commands = @import("commands.zig");
const firstrun_ui = @import("firstrun.zig");

const gpa = std.heap.c_allocator;

const W: f64 = 560;
const pad: f64 = 24;
const cw: f64 = W - 2 * pad;

const Step = enum { setup, finish };

var win: ?objc.Object = null;
var view: objc.Object = undefined;
var delegate: ?objc.Object = null;
var step: Step = .setup;
var found: fr.Found = .{};
var tog: [3]bool = @splat(false);
var hover: Hit = .none;
var anim_start: i64 = 0;
var anim_gen: u32 = 0;
var granting = false;
/// The five permission states, read when the card opens, when the app comes to the front, and after an answer: never per
/// frame or per mouse move (the folder and Full Disk Access reads open a folder).
var st_cache: [perm_kinds.len]perms.Status = @splat(.unknown);
var scanning = std.atomic.Value(bool).init(false);

const Hit = union(enum) { none, grant_all, perm: usize, toggle: usize, skip, cont, tile: usize, start };

fn hitEq(a: Hit, b: Hit) bool {
    return std.meta.eql(a, b);
}

/// W4 B, Midnight ink: a deeper ground, a brighter teal and sand as the warm accent. The numbers are the proposal's.
pub fn inkPalette() theme.Palette {
    var p = wnd.palette;
    const c = theme.Color.rgb;
    if (p.is_light) {
        p.background = c(0xf3, 0xf8, 0xf7);
        p.surface = c(0xe0, 0xee, 0xec);
        p.text = c(0x13, 0x28, 0x2b);
        p.secondary = c(0x4a, 0x60, 0x62);
        p.accent = c(0x00, 0x68, 0x5e);
        p.accent_fg = c(0xff, 0xff, 0xff);
        p.warning = c(0x85, 0x56, 0x0a);
    } else {
        p.background = c(0x0f, 0x1a, 0x1d);
        p.surface = c(0x17, 0x26, 0x29);
        p.text = c(0xe9, 0xf2, 0xf1);
        p.secondary = c(0xa9, 0xbc, 0xbb);
        p.accent = c(0x45, 0xd6, 0xc4);
        p.accent_fg = c(0x06, 0x20, 0x1d);
        p.warning = c(0xf0, 0xc2, 0x7a);
    }
    p.sidebar = p.background;
    p.surface_hover = p.surface.mix(0.10, p.text);
    p.surface_raised = p.surface_hover;
    p.tertiary = p.secondary.mix(0.35, p.background);
    return p;
}

// Entry points

/// At launch: shows the card once, when the first-run flag file does not exist. Not in test mode.
pub fn startAtLaunch() void {
    if (u.test_mode) return;
    var fb: [700]u8 = undefined;
    const p = paths.firstRunFile(&fb) orelse return;
    if (fsutil.exists(p)) return;
    begin(false);
}

/// "Welcome to Agents...", the Permissions health row's Review button.
pub fn show() void {
    begin(true);
}

/// The scan of the agents runs on a worker; the window opens when it is done.
fn begin(force: bool) void {
    if (u.test_mode) return;
    if (scanning.swap(true, .acq_rel)) return;
    const j = gpa.create(Scan) catch {
        scanning.store(false, .release);
        return;
    };
    j.* = .{ .force = force };
    const t = std.Thread.spawn(.{}, scanWorker, .{j}) catch {
        gpa.destroy(j);
        scanning.store(false, .release);
        return;
    };
    t.detach();
}

const Scan = struct { force: bool, found: fr.Found = .{} };

fn scanWorker(j: *Scan) void {
    j.found = firstrun_ui.scan();
    u.onMain(j, scanned);
}

fn scanned(ctx: ?*anyopaque) callconv(.c) void {
    const j: *Scan = @ptrCast(@alignCast(ctx.?));
    const force = j.force;
    const f = j.found;
    gpa.destroy(j);
    scanning.store(false, .release);
    if (!force) if (wnd.current()) |w| if (overlay.isBlocking(w.ns)) return; // another dialog is open: next launch
    // Written when the card first shows, so a quit or crash with the card open does not bring it back (the close paths write it too).
    if (!force) markDone();
    found = f;
    tog = .{ f.claude or manager.enabled(.claude), f.kiro or manager.enabled(.kiro), f.codex or manager.enabled(.codex) };
    step = .setup;
    present();
}

fn present() void {
    perms.on_change_welcome = refresh;
    grantpanel.on_granted = refresh;
    perms.refreshNotifications();
    reread();
    for ([_]manager.Provider{ .claude, .kiro, .codex }, 0..) |p, i| if (found_of(i)) manager.authRefresh(p, false);
    const h = heightOf(step);
    if (win == null) make(h) else {
        zoom.fitWindow(win.?, W, h);
        view.msgSend(void, "setNeedsDisplay:", .{true});
    }
    startEntrance();
    const w = win.?;
    w.msgSend(void, "center", .{});
    w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    u.activate();
}

fn found_of(i: usize) bool {
    return switch (i) {
        0 => found.claude,
        1 => found.kiro,
        else => found.codex,
    };
}

// Layout (top-down, in points)

fn heightOf(s: Step) f64 {
    return switch (s) {
        .setup => 640,
        .finish => 452,
    };
}

const perm_kinds = [_]perms.Kind{ .notifications, .desktop, .documents, .downloads, .full_disk };
const perms_y: f64 = 152;
const perms_head: f64 = 38;
const perm_h: f64 = 40;
const agents_y: f64 = 402;
const agents_head: f64 = 34;
const agent_h: f64 = 44;
const foot_y: f64 = 584;
const tiles_y: f64 = 156;
const tile_h: f64 = 68;
const tile_gap: f64 = 10;

fn rect(x: f64, y: f64, w: f64, h: f64) u.Rect {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

fn permRow(i: usize) u.Rect {
    return rect(pad, perms_y + perms_head + @as(f64, @floatFromInt(i)) * perm_h, cw, perm_h);
}
fn permBtn(i: usize) u.Rect {
    const r = permRow(i);
    return rect(r.x + r.w - 12 - 88, r.y + 7, 88, 26);
}
fn grantAllRect() u.Rect {
    return rect(pad + cw - 12 - 96, perms_y + 6, 96, 26);
}
fn agentRow(i: usize) u.Rect {
    return rect(pad, agents_y + agents_head + @as(f64, @floatFromInt(i)) * agent_h, cw, agent_h);
}
fn toggleRect(i: usize) u.Rect {
    const r = agentRow(i);
    return rect(r.x + r.w - 12 - 38, r.y + 12, 38, 20);
}
fn contRect() u.Rect {
    return rect(W - pad - 120, foot_y, 120, 32);
}
fn skipRect() u.Rect {
    return rect(W - pad - 120 - 12 - 120, foot_y, 120, 32);
}
fn tileRect(i: usize) u.Rect {
    return rect(pad, tiles_y + @as(f64, @floatFromInt(i)) * (tile_h + tile_gap), cw, tile_h);
}
fn startRect() u.Rect {
    return rect(W - pad - 120, tiles_y + 3 * (tile_h + tile_gap) + 4, 120, 32);
}

fn inRect(r: u.Rect, p: u.Point) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

fn reread() void {
    for (perm_kinds, 0..) |k, i| st_cache[i] = perms.status(k);
}

fn hitAt(p: u.Point) Hit {
    switch (step) {
        .setup => {
            if (inRect(grantAllRect(), p)) return .grant_all;
            for (perm_kinds, 0..) |_, i| if (inRect(permBtn(i), p) and st_cache[i] != .granted) return .{ .perm = i };
            for (0..3) |i| if (inRect(toggleRect(i), p) or (inRect(agentRow(i), p) and found_of(i))) return .{ .toggle = i };
            if (inRect(skipRect(), p)) return .skip;
            if (inRect(contRect(), p)) return .cont;
        },
        .finish => {
            for (0..3) |i| if (inRect(tileRect(i), p)) return .{ .tile = i };
            if (inRect(startRect(), p)) return .start;
        },
    }
    return .none;
}

// Entrance (W5 B)

fn startEntrance() void {
    anim_gen +%= 1;
    if (!runtime.settings.welcome_animation or overlay.reduceMotion()) {
        anim_start = 0;
        return;
    }
    anim_start = u.nowMs();
    u.onMainAfter(16, @ptrFromInt(@as(usize, anim_gen)), entranceTick);
}

fn entranceTick(ctx: ?*anyopaque) callconv(.c) void {
    if (@intFromPtr(ctx) != anim_gen) return;
    const w = win orelse return;
    // Only while the window is on screen: a hidden window ends the chain.
    if (!w.getProperty(bool, "isVisible")) {
        anim_start = 0;
        return;
    }
    view.msgSend(void, "setNeedsDisplay:", .{true});
    if (onboard.entranceDone(u.nowMs(), anim_start, blockCount())) {
        anim_start = 0;
        return;
    }
    u.onMainAfter(16, ctx, entranceTick);
}

fn blockCount() usize {
    return if (step == .setup) 4 else 5;
}

// Drawing

var cur_a: f64 = 1;
var cur_dy: f64 = 0;
var cur_bg: theme.Color = undefined;

fn block(i: usize) void {
    const e = onboard.entrance(u.nowMs(), anim_start, i, overlay.reduceMotion());
    cur_a = e.alpha;
    cur_dy = e.dy;
}

fn fade(c: theme.Color) theme.Color {
    return c.mix(1 - cur_a, cur_bg);
}

fn dy(r: u.Rect) u.Rect {
    return .{ .x = r.x, .y = r.y + cur_dy, .w = r.w, .h = r.h };
}

fn fillR(r: u.Rect, radius: f64, c: theme.Color, a: f64) void {
    draw.fillRound(dy(r), radius, c, a * cur_a);
}

fn strokeR(r: u.Rect, radius: f64, c: theme.Color, a: f64) void {
    draw.strokeRound(dy(r), radius, c, a * cur_a, look.stroke.hairline);
}

fn txt(s: []const u8, x: f64, cy: f64, w: f64, size: f64, c: theme.Color, face: draw.Face) void {
    draw.textMid(s, x, cy + cur_dy, w, size, fade(c), face);
}

fn txtC(s: []const u8, cy: f64, size: f64, c: theme.Color, face: draw.Face) void {
    const tw = @min(draw.textWidth(s, size, face), cw);
    txt(s, (W - tw) / 2, cy, tw + 2, size, c, face);
}

fn sym(name: [:0]const u8, cx: f64, cy: f64, size: f64, c: theme.Color) void {
    draw.symbolAt(name, cx, cy + cur_dy, size, look.weight.medium, c, cur_a);
}

fn chip(label: []const u8, right: f64, cy: f64, c: theme.Color) void {
    const tw = draw.textWidth(label, 11, .medium);
    const r = rect(right - tw - 16, cy - 10, tw + 16, 20);
    fillR(r, 10, c, 0.18);
    txt(label, r.x + 8, cy, tw + 4, 11, c, .medium);
}

fn button(r: u.Rect, label: []const u8, kind: draw.ButtonKind, hot: bool, p: theme.Palette) void {
    const rr = dy(r);
    draw.button(rr, "", 13, 8, kind, hot, p);
    const tw = @min(draw.textWidth(label, 13, .medium), r.w - 8);
    const col = switch (kind) {
        .primary => p.accent_fg,
        .normal => p.text,
        .danger => p.danger,
    };
    draw.textMid(label, rr.x + (rr.w - tw) / 2, rr.y + rr.h / 2, tw + 4, 13, col, .medium);
}

fn permSym(k: perms.Kind) [:0]const u8 {
    return switch (k) {
        .notifications => "bell.fill",
        .desktop => "menubar.dock.rectangle",
        .documents => "doc.fill",
        .downloads => "arrow.down.circle.fill",
        .full_disk => "externaldrive.fill",
    };
}

fn permNote(k: perms.Kind) []const u8 {
    return switch (k) {
        .notifications => "Tells you when an agent finishes or needs you",
        .desktop => "Folders you work in",
        .documents => "Folders you work in",
        .downloads => "Files agents fetch",
        .full_disk => "Optional. Mail, Safari data, protected folders",
    };
}

fn permLabel(k: perms.Kind, st: perms.Status) []const u8 {
    if (k == .full_disk) return "Guide\u{2026}";
    return switch (st) {
        .not_asked => "Allow",
        .not_granted, .unknown => "Settings",
        .granted => "",
    };
}

fn drawRect(_: u.Id, _: u.Sel, _: u.Rect) callconv(.c) void {
    const p = inkPalette();
    cur_bg = p.background;
    const b = rect(0, 0, W, heightOf(step));
    draw.fillRect(b, p.background, 1);
    switch (step) {
        .setup => drawSetup(p),
        .finish => drawFinish(p),
    }
}

fn header(p: theme.Palette, title: []const u8, sub: []const u8) void {
    block(0);
    fillR(rect(W / 2 - 34, 22, 68, 68), 16, p.surface, 1);
    draw.appIcon(dy(rect(W / 2 - 28, 28, 56, 56)));
    txtC(title, 108, 22, p.text, .rounded_semibold);
    txtC(sub, 134, 13, p.secondary, .regular);
}

fn drawSetup(p: theme.Palette) void {
    header(p, "Welcome to MeowTerm", "Set up in one card, about 30 seconds.");
    // Permissions
    block(1);
    const pc = rect(pad, perms_y, cw, perms_head + 5 * perm_h);
    fillR(pc, 12, p.surface, 1);
    strokeR(pc, 12, p.text, 0.10);
    txt("Permissions", pad + 16, perms_y + perms_head / 2, 200, 13, p.text, .semibold);
    const ga = grantAllRect();
    button(ga, if (granting) "Asking\u{2026}" else "Grant all", .primary, hitEq(hover, .grant_all), p);
    for (perm_kinds, 0..) |k, i| {
        const r = permRow(i);
        const cy = r.y + r.h / 2;
        draw.fillRect(dy(rect(r.x + 16, r.y, r.w - 32, look.stroke.hairline)), p.text, 0.08 * cur_a);
        const st = st_cache[i];
        sym(permSym(k), r.x + 28, cy, 14, if (st == .granted) p.accent else p.secondary);
        txt(perms.title(k), r.x + 50, cy - 8, 260, 13, p.text, .medium);
        txt(permNote(k), r.x + 50, cy + 9, 300, 11, p.secondary, .regular);
        if (st == .granted) {
            chip("Granted", r.x + r.w - 12, cy, p.accent);
        } else {
            if (st == .not_granted) chip("Off", r.x + r.w - 12 - 88 - 8, cy, p.warning);
            button(permBtn(i), permLabel(k, st), .normal, hitEq(hover, .{ .perm = i }), p);
        }
    }
    // Agents
    block(2);
    const ac = rect(pad, agents_y, cw, agents_head + 3 * agent_h);
    fillR(ac, 12, p.surface, 1);
    strokeR(ac, 12, p.text, 0.10);
    txt("Agents on this Mac", pad + 16, agents_y + agents_head / 2, 220, 13, p.text, .semibold);
    txt("Switch on the ones History should list", pad + cw - 16 - 230, agents_y + agents_head / 2, 230, 11, p.secondary, .regular);
    const names = [_][]const u8{ "Claude", "Kiro", "Codex" };
    const provs = [_]manager.Provider{ .claude, .kiro, .codex };
    for (0..3) |i| {
        const r = agentRow(i);
        const cy = r.y + r.h / 2;
        draw.fillRect(dy(rect(r.x + 16, r.y, r.w - 32, look.stroke.hairline)), p.text, 0.08 * cur_a);
        draw.providerMark(provs[i], r.x + 28, cy + cur_dy, 18, fade(p.text), fade(p.accent));
        txt(names[i], r.x + 50, cy - 8, 160, 13, p.text, .medium);
        txt(if (found_of(i)) "Found on this Mac" else "Not found", r.x + 50, cy + 9, 160, 11, p.secondary, .regular);
        if (found_of(i)) {
            const a = manager.authOf(provs[i]);
            const label: []const u8 = switch (a.status) {
                .signed_in => "Signed in",
                .signed_out => "Sign in needed",
                .checking => "Checking\u{2026}",
                .unknown => "Sign-in unknown",
            };
            const col = switch (a.status) {
                .signed_in => p.accent,
                .signed_out => p.warning,
                else => p.secondary,
            };
            chip(label, r.x + r.w - 12 - 38 - 12, cy, col);
        }
        const tr = toggleRect(i);
        const on = tog[i];
        fillR(tr, 10, if (on) p.accent else p.text, if (on) 1 else 0.18);
        draw.fillDot(tr.x + (if (on) tr.w - 10 else 10), tr.y + tr.h / 2 + cur_dy, 14, fade(if (on) p.accent_fg else p.background));
    }
    // Footer
    block(3);
    button(skipRect(), "Skip for now", .normal, hitEq(hover, .skip), p);
    button(contRect(), "Continue", .primary, hitEq(hover, .cont), p);
}

const tile_titles = [3][]const u8{ "Open a new tab", "Search every past chat", "Find anything with the palette" };
const tile_notes = [3][]const u8{ "A terminal tab. Start Claude, Kiro or Codex from the bar under it.", "History lists your Claude, Kiro and Codex sessions. Search, then resume one.", "Type to find an action, a folder or a tab." };
const tile_keys = [3][]const u8{ "\u{2318}T", "\u{21E7}\u{2318}H", "\u{2318}K" };
const tile_syms = [3][:0]const u8{ "plus.square", "clock.arrow.circlepath", "magnifyingglass" };

fn drawFinish(p: theme.Palette) void {
    header(p, "You are set", "Three things to try. Each one is a click.");
    for (0..3) |i| {
        block(1 + i);
        const r = tileRect(i);
        const hot = hitEq(hover, .{ .tile = i });
        fillR(r, 12, if (hot) p.surface_hover else p.surface, 1);
        strokeR(r, 12, p.text, 0.10);
        sym(tile_syms[i], r.x + 32, r.y + r.h / 2, 18, p.accent);
        txt(tile_titles[i], r.x + 62, r.y + r.h / 2 - 11, 330, 14, p.text, .semibold);
        txt(tile_notes[i], r.x + 62, r.y + r.h / 2 + 10, r.w - 62 - 90, 11, p.secondary, .regular);
        chip(tile_keys[i], r.x + r.w - 16, r.y + r.h / 2, p.accent);
    }
    block(4);
    button(startRect(), "Start", .primary, hitEq(hover, .start), p);
}

// Mouse and keys

fn isFlipped(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn acceptsFirst(_: u.Id, _: u.Sel) callconv(.c) bool {
    return true;
}

fn pointOf(self: u.Id, ev: u.Id) u.Point {
    return u.obj(self).msgSend(u.Point, "convertPoint:fromView:", .{ u.obj(ev).getProperty(u.Point, "locationInWindow"), @as(?*anyopaque, null) });
}

fn mouseMoved(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    const h = hitAt(pointOf(self, ev));
    if (!hitEq(h, hover)) {
        hover = h;
        u.obj(self).msgSend(void, "setNeedsDisplay:", .{true});
    }
}

fn mouseDown(self: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    activate(hitAt(pointOf(self, ev)));
}

fn keyDown(_: u.Id, _: u.Sel, ev: u.Id) callconv(.c) void {
    switch (u.obj(ev).getProperty(u16, "keyCode")) {
        53 => if (win) |w| w.msgSend(void, "performClose:", .{@as(?*anyopaque, null)}),
        36, 76 => activate(if (step == .setup) .cont else .start),
        else => {},
    }
}

fn activate(h: Hit) void {
    switch (h) {
        .none => {},
        .grant_all => grantAll(),
        .perm => |i| permAction(perm_kinds[i]),
        .toggle => |i| {
            tog[i] = !tog[i];
            redraw();
        },
        .skip => if (win) |w| w.msgSend(void, "performClose:", .{@as(?*anyopaque, null)}),
        .cont => {
            // Agents first, then the finish card. The flag file is written now: the card never comes back by itself.
            firstrun_ui.enable(.{ .claude = tog[0], .kiro = tog[1], .codex = tog[2] });
            markDone();
            step = .finish;
            hover = .none;
            if (win) |w| zoom.fitWindow(w, W, heightOf(.finish));
            startEntrance();
            redraw();
        },
        .tile => |i| finishWith(@as(?usize, i)),
        .start => finishWith(null),
    }
}

fn finishWith(tile: ?usize) void {
    const w = win orelse return;
    w.msgSend(void, "performClose:", .{@as(?*anyopaque, null)});
    if (tile) |i| u.onMainAfter(150, @ptrFromInt(i + 1), tileCb);
}

fn tileCb(ctx: ?*anyopaque) callconv(.c) void {
    switch (@intFromPtr(ctx) - 1) {
        0 => commands.run(.new_tab),
        1 => commands.run(.history_toggle),
        else => commands.run(.command_palette),
    }
}

fn redraw() void {
    if (win != null) view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// A permission or sign-in state changed: draw again when the card is on screen.
pub fn refresh() void {
    const w = win orelse return;
    if (!w.getProperty(bool, "isVisible")) return;
    reread();
    view.msgSend(void, "setNeedsDisplay:", .{true});
}

/// The app came to the front (the user may have changed a permission in System Settings): read again, once.
pub fn activated() void {
    const w = win orelse return;
    if (!w.getProperty(bool, "isVisible")) return;
    perms.refreshNotifications();
    grantpanel.activated();
    reread();
    view.msgSend(void, "setNeedsDisplay:", .{true});
}

// Permissions

/// One row's button. A permission is asked at most once from here: not asked, the system's own question; otherwise the
/// matching Settings pane (perms.act does the same on the Settings page).
fn permAction(k: perms.Kind) void {
    const st = st_cache[std.mem.indexOfScalar(perms.Kind, &perm_kinds, k).?];
    switch (k) {
        .full_disk => if (runtime.settings.permissions_guide) grantpanel.open() else perms.act(k, st),
        .desktop, .documents, .downloads => if (st == .not_asked or st == .unknown) askFolders(.{ k == .desktop, k == .documents, k == .downloads }) else perms.act(k, st),
        .notifications => perms.act(k, st),
    }
    redraw();
}

const Ask = struct { want: [3]bool };

fn askFolders(want: [3]bool) void {
    if (granting) return;
    const a = gpa.create(Ask) catch return;
    a.* = .{ .want = want };
    granting = true;
    const t = std.Thread.spawn(.{}, askWorker, .{a}) catch {
        gpa.destroy(a);
        granting = false;
        return;
    };
    t.detach();
}

/// Each question blocks until it is answered, so it runs on a worker, one folder after the other.
fn askWorker(a: *Ask) void {
    const kinds = [3]perms.Kind{ .desktop, .documents, .downloads };
    for (kinds, 0..) |k, i| if (a.want[i]) perms.askFolder(k);
    u.onMain(a, askDone);
}

fn askDone(ctx: ?*anyopaque) callconv(.c) void {
    const a: *Ask = @ptrCast(@alignCast(ctx.?));
    gpa.destroy(a);
    granting = false;
    reread();
    redraw();
}

/// Grant all: the notification question if it was never asked, then each folder never asked, one after the other. Full Disk
/// Access cannot be granted by a click, so it stays with its guide.
fn grantAll() void {
    const plan = onboard.grantPlan(
        st_cache[0] == .not_asked,
        .{ st_cache[1] == .not_asked, st_cache[2] == .not_asked, st_cache[3] == .not_asked },
    );
    if (onboard.planIsEmpty(plan)) {
        // Nothing left to ask: the one open item is the guide for Full Disk Access.
        if (st_cache[4] != .granted and runtime.settings.permissions_guide) grantpanel.open();
        return;
    }
    if (plan.notifications) notify.requestAuth();
    askFolders(plan.folders);
    redraw();
}

// Window

fn markDone() void {
    var fb: [700]u8 = undefined;
    const p = paths.firstRunFile(&fb) orelse return;
    paths.makeParents(p);
    if (!paths.writeAll(p, "1\n")) u.log("onboarding: flag not written", .{});
}

fn willClose(_: u.Id, _: u.Sel, _: u.Id) callconv(.c) void {
    anim_gen +%= 1;
    anim_start = 0;
    perms.on_change_welcome = null;
    grantpanel.on_granted = null;
    grantpanel.close();
    markDone();
}

fn make(h: f64) void {
    const cls = u.defineClass("NSView", "MTOnboardView", null, .{
        .{ "isFlipped", isFlipped },
        .{ "acceptsFirstResponder", acceptsFirst },
        .{ "drawRect:", drawRect },
        .{ "mouseDown:", mouseDown },
        .{ "mouseMoved:", mouseMoved },
        .{ "keyDown:", keyDown },
        .{ "performKeyEquivalent:", u.closeOnCmdW },
    }, null);
    const dcls = u.defineClass("NSObject", "MTOnboardDelegate", null, .{.{ "windowWillClose:", willClose }}, null);
    const d = dcls.msgSend(objc.Object, "new", .{});
    delegate = d;
    const frame = u.Rect{ .x = 0, .y = 0, .w = W, .h = h };
    const w = u.cls("NSWindow").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithContentRect:styleMask:backing:defer:", .{ frame, @as(u64, 1 | 2 | 4 | (1 << 15)), @as(u64, 2), false });
    w.msgSend(void, "setTitlebarAppearsTransparent:", .{true});
    w.msgSend(void, "setTitleVisibility:", .{@as(i64, 1)});
    w.msgSend(void, "setTitle:", .{u.str("Welcome to MeowTerm").value});
    w.msgSend(void, "setReleasedWhenClosed:", .{false});
    w.msgSend(void, "setDelegate:", .{d.value});
    view = cls.msgSend(objc.Object, "alloc", .{}).msgSend(objc.Object, "initWithFrame:", .{frame});
    const area = u.cls("NSTrackingArea").msgSend(objc.Object, "alloc", .{})
        .msgSend(objc.Object, "initWithRect:options:owner:userInfo:", .{ u.Rect{ .x = 0, .y = 0, .w = 0, .h = 0 }, @as(u64, 0x02 | 0x80 | 0x200), view.value, @as(?*anyopaque, null) });
    view.msgSend(void, "addTrackingArea:", .{area.value});
    area.msgSend(void, "release", .{});
    w.msgSend(void, "setContentView:", .{view.value});
    zoom.fitWindow(w, W, h);
    win = w;
    _ = w.msgSend(bool, "makeFirstResponder:", .{view.value});
}
