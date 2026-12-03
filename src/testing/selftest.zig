//! MEOWTERM_SELFTEST=<dir> (or --selftest <dir>, or the MeowTermSelftest user default) drives the
//! Phase 2 checks from inside the app. Keys and mouse events are synthetic NSEvents sent through
//! the window's normal dispatch, so keyDown, performKeyEquivalent, the sidebar's mouse handlers and
//! the model all run as they do for a real user. Real keyboard input needs an Accessibility grant
//! that this host does not have. <dir>/mode holds "a" (build state, then quit) or "b" (the relaunch).
//! Screenshots are requested from outside: a shot writes <dir>/shot-<name> with the window number
//! and scripts/phase2-check.sh runs screencapture on it.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const ws = @import("../model/workspace.zig");
const window = @import("../ui/window.zig");
const Win = window.Win;
const sidebar = @import("../ui/sidebar.zig");
const geometry = @import("../ui/geometry.zig");
const look = @import("../ui/look.zig");
const confirm = @import("../ui/confirm.zig");
const runtime = @import("../ghostty/runtime.zig");
const themes = @import("../ui/themes.zig");
const theme = @import("../ui/theme.zig");
const paths = @import("../app/paths.zig");
const gpa = std.heap.c_allocator;

const MOD_SHIFT: u64 = 1 << 17;
const MOD_CTRL: u64 = 1 << 18;
const MOD_ALT: u64 = 1 << 19;
const MOD_CMD: u64 = 1 << 20;

var dir_buf: [512]u8 = undefined;
var dir: []const u8 = "";
var mode: u8 = 'a';
var enabled = false;
var started = false;

fn path(buf: []u8, name: []const u8) [:0]const u8 {
    return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, name }, 0) catch "";
}

fn cur() *Win {
    return window.current().?;
}

const Step = struct { wait_ms: u64, run: *const fn () void };

fn s(wait: u64, run: *const fn () void) Step {
    return .{ .wait_ms = wait, .run = run };
}

// Ids captured while the script runs, so later steps find tabs by name and not by row number.
var t: [8]ws.Id = @splat(0);
var g: [4]ws.Id = @splat(0);

fn capture(comptime i: usize) *const fn () void {
    return struct {
        fn f() void {
            t[i] = cur().model.active;
            u.log("selftest: t{d} = tab {d}", .{ i, t[i] });
        }
    }.f;
}

fn captureGroup(comptime gi: usize, comptime ti: usize) *const fn () void {
    return struct {
        fn f() void {
            g[gi] = cur().model.groupOf(t[ti]) orelse 0;
            u.log("selftest: g{d} = group {d}", .{ gi, g[gi] });
        }
    }.f;
}

fn typeLine(comptime str: []const u8) *const fn () void {
    return struct {
        fn f() void {
            typeText(str ++ "\r");
        }
    }.f;
}

fn typeRaw(comptime str: []const u8) *const fn () void {
    return struct {
        fn f() void {
            typeText(str);
        }
    }.f;
}

fn shot(comptime name: []const u8) *const fn () void {
    return struct {
        fn f() void {
            requestShot(name);
        }
    }.f;
}

fn chord(comptime chars: []const u8, comptime code: u16, comptime mods: u64) *const fn () void {
    return struct {
        fn f() void {
            appKey(chars, code, mods);
        }
    }.f;
}

fn clickTab(comptime i: usize, comptime clicks: i64) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const row = sidebar.rowOfTab(w, t[i]) orelse return u.log("selftest: tab {d} has no row", .{i});
            clickAt(w, 80, rowY(w, row), clicks);
        }
    }.f;
}

fn clickClose(comptime i: usize) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const row = sidebar.rowOfTab(w, t[i]) orelse return u.log("selftest: tab {d} has no row", .{i});
            clickAt(w, w.side.getProperty(u.Rect, "bounds").w - 20, rowY(w, row), 1);
        }
    }.f;
}

fn clickHeader(comptime gi: usize, comptime clicks: i64, comptime close: bool) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const row = sidebar.rowOfGroup(w, g[gi]) orelse return u.log("selftest: group {d} has no row", .{gi});
            const x: f64 = if (close) w.side.getProperty(u.Rect, "bounds").w - 20 else 90;
            clickAt(w, x, rowY(w, row), clicks);
        }
    }.f;
}

const Spot = enum { onto, before, after, below_all };

fn dragBegin(comptime i: usize) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const row = sidebar.rowOfTab(w, t[i]) orelse return u.log("selftest: tab {d} has no row", .{i});
            const y = rowY(w, row);
            mouseSide(w, 1, 80, y, 1);
            mouseSide(w, 6, 80, y + 6, 1); // past the 4 point threshold
            last_y = y + 6;
        }
    }.f;
}

fn dragTo(comptime i: usize, comptime spot: Spot) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            var y: f64 = undefined;
            if (spot == .below_all) {
                y = geometry.rowTop(w.rows.items, w.rows.items.len, w.side_state.scroll) + 12;
            } else {
                const row = sidebar.rowOfTab(w, t[i]) orelse return u.log("selftest: tab {d} has no row", .{i});
                const top = geometry.rowTop(w.rows.items, row, w.side_state.scroll);
                y = switch (spot) {
                    .onto => top + 15,
                    .before => top + 3,
                    .after => top + look.sidebar.row_h - 3,
                    .below_all => unreachable,
                };
            }
            // Several small moves, as a hand makes them.
            const from = last_y;
            var k: f64 = 1;
            while (k <= 4) : (k += 1) mouseSide(w, 6, 80, from + (y - from) * k / 4, 1);
            last_y = y;
            u.log("selftest: drag to y={d:.0} target row={d} zone={s}", .{ y, if (w.side_state.target) |tg| tg.row else 99, if (w.side_state.target) |tg| @tagName(tg.zone) else "none" });
        }
    }.f;
}

var last_y: f64 = 0;

fn dragEnd() void {
    const w = cur();
    u.log("selftest: drop, dwell={}", .{w.side_state.dwell_on});
    mouseSide(w, 2, 80, last_y, 1);
}

fn viaMenu(comptime is_group: bool, comptime which: usize, comptime tag: i64) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            w.side_state.menu = .{ .is_group = is_group, .id = if (is_group) g[which] else t[which] };
            sidebar.runMenu(w, tag);
            u.log("selftest: menu command {d} on {s}", .{ tag, if (is_group) "group" else "tab" });
        }
    }.f;
}

fn setConfirm(comptime v: ?bool) *const fn () void {
    return struct {
        fn f() void {
            confirm.auto_answer = v;
        }
    }.f;
}

// Mode a: the main run.

const steps_a = [_]Step{
    s(3500, initial),
    s(100, capture(0)),
    s(300, shot("2-initial")),
    // 4 more tabs through Cmd+T (the MeowTerm key table).
    s(300, chord("t", 17, MOD_CMD)),
    s(1500, capture(1)),
    s(100, focusCheck),
    s(300, chord("t", 17, MOD_CMD)),
    s(1500, capture(2)),
    s(100, focusCheck),
    s(300, chord("t", 17, MOD_CMD)),
    s(1500, capture(3)),
    s(100, focusCheck),
    s(300, chord("t", 17, MOD_CMD)),
    s(1500, capture(4)),
    s(100, focusCheck),
    // Select by click, selection on mouse-up.
    s(300, clickTab(0, 1)),
    s(700, focusCheck),
    // Hold tab 1 over tab 0 for the dwell: group them.
    s(300, dragBegin(1)),
    s(100, dragTo(0, .onto)),
    s(450, shot("2-dwell")),
    s(100, dragEnd),
    s(800, shot("2-group-rename")),
    s(100, typeRaw("work\r")),
    s(900, focusCheck),
    s(100, captureGroup(0, 0)),
    s(300, dragBegin(3)),
    s(100, dragTo(2, .onto)),
    s(450, dragEnd),
    s(800, typeRaw("play\r")),
    s(900, focusCheck),
    s(100, captureGroup(1, 2)),
    // Drag tab 4 between the two members of group "work".
    s(300, dragBegin(4)),
    s(100, dragTo(1, .before)),
    s(100, dragEnd),
    s(800, focusCheck),
    s(100, shot("2-groups")),
    // Drag tab 3 out of "play" to the end of the list.
    s(300, dragBegin(3)),
    s(100, dragTo(0, .below_all)),
    s(100, dragEnd),
    s(800, focusCheck),
    s(100, dump),
    // Rename while the shell prints output.
    s(300, clickTab(1, 1)),
    s(600, typeLine("for i in $(seq 1 1200); do echo line $i; done")),
    s(150, clickTab(1, 2)),
    s(500, shot("2-rename-while-output")),
    s(100, typeRaw("build\r")),
    s(2500, focusCheck),
    s(100, dump),
    // Close the active tab with its close button, then a whole group.
    s(300, clickTab(2, 1)),
    s(600, clickClose(2)),
    s(800, focusCheck),
    s(100, clickHeader(1, 1, true)),
    s(800, focusCheck),
    s(100, dump),
    s(300, chord("t", 17, MOD_CMD | MOD_SHIFT)),
    s(1500, focusCheck),
    s(100, dump),
    // Fold and unfold a group.
    s(300, clickHeader(0, 1, false)),
    s(700, focusCheck),
    s(100, shot("2-folded")),
    s(100, clickHeader(0, 1, false)),
    s(700, focusCheck),
    // Number keys, Ctrl+Tab, move tab with Ctrl+Shift+PageDown.
    s(300, chord("2", 19, MOD_CMD)),
    s(700, focusCheck),
    s(100, chord("\t", 48, MOD_CTRL)),
    s(700, focusCheck),
    s(100, chord("\u{F72D}", 121, MOD_CTRL | MOD_SHIFT)),
    s(700, focusCheck),
    s(100, dump),
    // Sidebar: hide, show, collapse, expand.
    s(300, chord("\\", 42, MOD_CMD)),
    s(700, focusCheck),
    s(100, shot("2-sidebar-hidden")),
    s(100, chord("\\", 42, MOD_CMD)),
    s(700, focusCheck),
    s(100, chord("\\", 42, MOD_CMD | MOD_SHIFT)),
    s(700, focusCheck),
    s(100, shot("2-sidebar-collapsed")),
    s(100, chord("\\", 42, MOD_CMD | MOD_SHIFT)),
    s(700, focusCheck),
    // Looks and group edits through the context-menu commands.
    s(300, viaMenu(false, 0, 102)), // colour: green
    s(300, viaMenu(false, 0, 203)), // icon: the fourth preset
    s(300, viaMenu(true, 0, 304)), // group colour: orange
    s(300, viaMenu(true, 0, 400)), // group icon: the first preset
    s(700, focusCheck),
    s(100, shot("2-looks")),
    // Splits through Ghostty's own bindings, which arrive as NEW_SPLIT.
    s(300, chord("d", 2, MOD_CMD)),
    s(1500, focusCheck),
    s(100, chord("d", 2, MOD_CMD | MOD_SHIFT)),
    s(1500, focusCheck),
    s(100, shot("2-splits")),
    s(100, chord("[", 33, MOD_CMD)),
    s(700, focusCheck),
    s(100, chord("w", 13, MOD_CMD)),
    s(900, focusCheck),
    s(100, dump),
    // Check 3: activity in a background tab.
    s(300, chord("t", 17, MOD_CMD)),
    s(1500, capture(5)),
    s(100, logConfirm),
    s(100, typeLine("sleep 3; echo done; printf '\\a'")),
    s(300, clickTab(0, 1)),
    s(100, dump),
    s(4500, dump),
    s(100, shot("2-badge")),
    s(100, clickTab(5, 1)),
    s(700, dump),
    s(100, shot("2-badge-cleared")),
    // Close confirmation with a process running.
    s(300, typeLine("sleep 40")),
    s(600, logConfirm),
    s(100, setConfirm(false)),
    s(100, clickClose(5)),
    s(700, dump),
    s(100, setConfirm(true)),
    s(100, clickClose(5)),
    s(900, dump),
    // A second window.
    s(300, chord("n", 45, MOD_CMD)),
    s(3000, focusCheck),
    s(100, shot("2-two-windows")),
    s(100, chord("w", 13, MOD_CMD | MOD_SHIFT)),
    s(1200, dump),
    // Leave a known state: one tab sits in /tmp, then quit through the key table.
    s(300, typeLine("cd /tmp")),
    s(800, focusCheck),
    s(100, dump),
    s(300, finishA),
};

// Mode b: after the relaunch.
const steps_b = [_]Step{
    s(4500, dump),
    s(100, shot("2-restored")),
    s(300, typeLine("pwd > \"$MEOWTERM_SELFTEST/restore-pwd.txt\"")),
    s(1000, focusCheck),
    s(100, finishB),
};

fn stepsFor() []const Step {
    return switch (mode) {
        'a' => &steps_a,
        'c' => &steps_c,
        'd' => &steps_d,
        else => &steps_b,
    };
}

var next: usize = 0;
var hold_ms: u64 = 0;

fn runStep(_: ?*anyopaque) callconv(.c) void {
    const list = stepsFor();
    if (next >= list.len) return;
    const st = list[next];
    next += 1;
    hold_ms = 0;
    st.run();
    if (next < list.len) u.onMainAfter(list[next].wait_ms + hold_ms, null, runStep);
}

pub fn enable(d: [:0]const u8) void {
    _ = setenv("MEOWTERM_SELFTEST", d.ptr, 1);
    enabled = true;
    var buf: [600]u8 = undefined;
    const mf = std.fmt.bufPrintSentinel(&buf, "{s}/mode", .{d}, 0) catch return;
    if (std.c.fopen(mf, "r")) |f| {
        var c: [1]u8 = undefined;
        if (std.c.fread(&c, 1, 1, f) == 1) mode = c[0];
        _ = std.c.fclose(f);
    }
    const log = std.fmt.bufPrintSentinel(&buf, "{s}/app-{c}.log", .{ d, mode }, 0) catch return;
    const fd = std.c.open(log, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o644));
    if (fd >= 0) _ = std.c.dup2(fd, 2);
    confirm.auto_answer = true;
}

/// The MeowTermSelftest user default, set by scripts/phase2-check.sh.
pub fn dirFromDefaults() ?[:0]const u8 {
    return stringDefault("MeowTermSelftest");
}

pub fn isEnabled() bool {
    return enabled;
}

pub fn stringDefault(key: [:0]const u8) ?[:0]const u8 {
    const defaults = u.cls("NSUserDefaults").msgSend(objc.Object, "standardUserDefaults", .{});
    const v = defaults.msgSend(u.Id, "stringForKey:", .{u.str(key).value});
    if (v == null) return null;
    const p = u.obj(v).msgSend(?[*:0]const u8, "UTF8String", .{}) orelse return null;
    return std.mem.span(p);
}

extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;

pub fn windowOpened(w: *Win) void {
    _ = w;
    if (started) return;
    const d = std.mem.span(std.c.getenv("MEOWTERM_SELFTEST") orelse return);
    if (d.len == 0 or d.len >= dir_buf.len) return;
    started = true;
    @memcpy(dir_buf[0..d.len], d);
    dir = dir_buf[0..d.len];
    u.log("selftest: mode {c}, start", .{mode});
    const list = stepsFor();
    u.onMainAfter(list[0].wait_ms, null, runStep);
}

fn requestShot(name: []const u8) void {
    var buf: [600]u8 = undefined;
    var nb: [64]u8 = undefined;
    const p = path(&buf, std.fmt.bufPrint(&nb, "shot-{s}", .{name}) catch return);
    var body: [32]u8 = undefined;
    const b = std.fmt.bufPrint(&body, "{d}\n", .{cur().ns.getProperty(i64, "windowNumber")}) catch return;
    writeFile(p, b);
    hold_ms = 1500;
    u.log("selftest: shot {s}", .{name});
}

fn writeFile(p: [:0]const u8, data: []const u8) void {
    const f = std.c.fopen(p, "w") orelse return;
    _ = std.c.fwrite(data.ptr, 1, data.len, f);
    _ = std.c.fclose(f);
}

// Keys

fn keyFor(ch: u8) struct { code: u16, shift: bool, base: u8 } {
    // Index is the key code; \x01 marks codes with no character.
    const lower = "asdfhgzxcv\x01bqweryt123465=97-80]ou[ip\x01lj'k;\\,/nm.\x01 `";
    const shifted = "ASDFHGZXCV\x01BQWERYT!@#$^%+(&_*)}OU{IP\x01LJ\"K:|<?NM>\x01 ~";
    if (ch == '\r') return .{ .code = 36, .shift = false, .base = '\r' };
    if (ch == ' ') return .{ .code = 49, .shift = false, .base = ' ' };
    if (std.mem.indexOfScalar(u8, lower, ch)) |i| return .{ .code = @intCast(i), .shift = false, .base = ch };
    if (std.mem.indexOfScalar(u8, shifted, ch)) |i| return .{ .code = @intCast(i), .shift = true, .base = lower[i] };
    return .{ .code = 0, .shift = false, .base = ch };
}

fn keyEvent(ns: objc.Object, ty: u64, flags: u64, chars: []const u8, base: []const u8, code: u16) objc.Object {
    return u.cls("NSEvent").msgSend(objc.Object, "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:", .{
        ty,                                 u.Point{ .x = 0, .y = 0 },
        flags,                              @as(f64, 0),
        ns.getProperty(i64, "windowNumber"), @as(?*anyopaque, null),
        u.strn(chars).value,                u.strn(base).value,
        false,                              code,
    });
}

fn press(flags: u64, chars: []const u8, base: []const u8, code: u16) void {
    const ns = cur().ns;
    ns.msgSend(void, "sendEvent:", .{keyEvent(ns, 10, flags, chars, base, code).value});
    ns.msgSend(void, "sendEvent:", .{keyEvent(ns, 11, flags, chars, base, code).value});
}

fn typeText(str: []const u8) void {
    for (str) |ch| {
        const k = keyFor(ch);
        press(if (k.shift) MOD_SHIFT else 0, &.{ch}, &.{k.base}, k.code);
    }
}

// Chords go through NSApp sendEvent:, the path of a real keystroke: the key window's
// performKeyEquivalent (MeowTerm table, then Ghostty bindings), then the main menu.
fn appKey(chars: []const u8, code: u16, mods: u64) void {
    const nsapp = u.app();
    const ns = cur().ns;
    nsapp.msgSend(void, "activateIgnoringOtherApps:", .{true});
    ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    const down = keyEvent(ns, 10, mods, chars, chars, code);
    if (nsapp.getProperty(bool, "isActive")) {
        nsapp.msgSend(void, "sendEvent:", .{down.value});
        nsapp.msgSend(void, "sendEvent:", .{keyEvent(ns, 11, mods, chars, chars, code).value});
        u.log("selftest: chord code={d} mods={x} through NSApp sendEvent", .{ code, mods });
        return;
    }
    const by_window = ns.msgSend(bool, "performKeyEquivalent:", .{down.value});
    const by_menu = !by_window and nsapp.getProperty(objc.Object, "mainMenu").msgSend(bool, "performKeyEquivalent:", .{down.value});
    u.log("selftest: chord code={d} app inactive, window took it={} menu took it={}", .{ code, by_window, by_menu });
}

// Mouse

fn rowY(w: *Win, row: usize) f64 {
    return geometry.rowTop(w.rows.items, row, w.side_state.scroll) + look.sidebar.row_h / 2;
}

fn mouseSide(w: *Win, ty: u64, x: f64, y: f64, clicks: i64) void {
    const p = w.side.msgSend(u.Point, "convertPoint:toView:", .{ u.Point{ .x = x, .y = y }, @as(?*anyopaque, null) });
    const ev = u.cls("NSEvent").msgSend(objc.Object, "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:", .{
        ty, p, @as(u64, 0), @as(f64, 0), w.ns.getProperty(i64, "windowNumber"), @as(?*anyopaque, null), @as(i64, 0), clicks, @as(f32, if (ty == 2) 0 else 1),
    });
    w.ns.msgSend(void, "sendEvent:", .{ev.value});
}

fn clickAt(w: *Win, x: f64, y: f64, clicks: i64) void {
    const nsapp = u.app();
    nsapp.msgSend(void, "activateIgnoringOtherApps:", .{true});
    w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
    var k: i64 = 1;
    while (k <= clicks) : (k += 1) {
        mouseSide(w, 1, x, y, k);
        mouseSide(w, 2, x, y, k);
    }
}

// Reports

fn firstResponderPane(w: *Win) ?ws.Id {
    const fr = w.ns.getProperty(u.Id, "firstResponder");
    var it = w.surfaces.iterator();
    while (it.next()) |e| if (e.value_ptr.*.view.value == fr) return e.key_ptr.*;
    return null;
}

var check_n: usize = 0;

/// After a step: the model's active pane must be the first responder, and a typed line must reach
/// that pane's shell. The shell appends its own MEOWTERM_PANE, which the driver compares.
fn focusCheck() void {
    const w = cur();
    check_n += 1;
    const want = w.activePane() orelse 0;
    const got = firstResponderPane(w) orelse 0;
    const fr = w.ns.getProperty(objc.Object, "firstResponder");
    u.log("selftest: focus-check {d} expect pane {d} first responder pane {d} ({s}) match={}", .{ check_n, want, got, u.utf8(fr.msgSend(objc.Object, "className", .{})), want == got and want != 0 });
    var buf: [200]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "echo ok-{d}-$MEOWTERM_PANE >> \"$MEOWTERM_SELFTEST/focus-steps.txt\"; echo ok\r", .{check_n}) catch return;
    typeText(line);
    var eb: [64]u8 = undefined;
    var pb: [600]u8 = undefined;
    const exp = std.fmt.bufPrint(&eb, "ok-{d}-{d}\n", .{ check_n, want }) catch return;
    appendFile(path(&pb, "focus-expected.txt"), exp);
}

fn appendFile(p: [:0]const u8, data: []const u8) void {
    const f = std.c.fopen(p, "a") orelse return;
    _ = std.c.fwrite(data.ptr, 1, data.len, f);
    _ = std.c.fclose(f);
}

fn initial() void {
    u.log("selftest: window frame sidebar={d:.0} container={d:.0}", .{ cur().side.getProperty(u.Rect, "frame").w, cur().container.getProperty(u.Rect, "frame").w });
    dump();
}

fn logConfirm() void {
    const w = cur();
    const pane = w.activePane() orelse return;
    const s_ = w.surfaces.get(pane) orelse return;
    u.log("selftest: needs_confirm_quit pane {d} = {}", .{ pane, s_.needsConfirm() });
}

/// The whole model as the sidebar shows it.
fn dump() void {
    for (window.wins.items, 0..) |w, wi| {
        const fr = firstResponderPane(w);
        u.log("selftest: window {d}: {d} tabs, {d} rows, active tab {d}, sidebar visible={} collapsed={} width={d:.0}, first responder pane {d}", .{
            wi, w.model.tabCount(), w.rows.items.len, w.model.active, w.sidebar_visible, w.collapsed, w.side.getProperty(u.Rect, "frame").w, fr orelse 0,
        });
        for (w.rows.items, 0..) |r, i| switch (r) {
            .header => |gid| {
                const gr = w.model.group(gid).?;
                u.log("selftest:   row {d}: GROUP {d} \"{s}\" colour {d} folded={} tabs={d} icon={s}", .{ i, gid, gr.name, gr.color, gr.folded, gr.tabs.items.len, gr.icon orelse "-" });
            },
            .tab => |id| {
                const tb = w.model.tab(id).?;
                u.log("selftest:   row {d}: {s}tab {d} \"{s}\" cwd={s} badge={} active={} panes={d} colour={d} icon={s}", .{
                    i,
                    if (w.model.groupOf(id) != null) "  " else "",
                    id,
                    w.model.displayTitle(id),
                    w.model.activeCwd(id) orelse "-",
                    tb.badge,
                    id == w.model.active,
                    tb.panes.count(),
                    if (tb.color) |c| @as(i32, c) else -1,
                    tb.icon orelse "-",
                });
            },
        };
    }
}

fn finishA() void {
    var buf: [600]u8 = undefined;
    writeFile(path(&buf, "done-a"), "1\n");
    u.log("selftest: mode a done, quitting through Cmd+Q", .{});
    appKey("q", 12, MOD_CMD);
}

fn finishB() void {
    var buf: [600]u8 = undefined;
    writeFile(path(&buf, "done-b"), "1\n");
    u.log("selftest: mode b done", .{});
}

// Phase 3: config, key rebinding, theme picker, sound and bounce, split dividers.
// scripts/phase3-check.sh writes <dir>/ghostty-config and <dir>/meowterm-config before the run; the
// app reads them through paths.zig (the MeowTermConfigDir default), never the user's own files.

fn check(label: []const u8, ok: bool) void {
    u.log("selftest: CHECK {s}: {s}", .{ label, if (ok) "PASS" else "FAIL" });
}

fn cfgFile(comptime name: []const u8, comptime text: []const u8) *const fn () void {
    return struct {
        fn f() void {
            var buf: [600]u8 = undefined;
            writeFile(path(&buf, name), text);
            u.log("selftest: wrote {s}", .{name});
        }
    }.f;
}

fn cfgAppend(comptime name: []const u8, comptime text: []const u8) *const fn () void {
    return struct {
        fn f() void {
            var buf: [600]u8 = undefined;
            appendFile(path(&buf, name), text);
            u.log("selftest: appended to {s}: {s}", .{ name, std.mem.trimEnd(u8, text, "\n") });
        }
    }.f;
}

fn hex(c: theme.Color, buf: *[7]u8) []const u8 {
    return c.hex(buf);
}

/// The terminal background (from the live Ghostty config) and the sidebar background must agree,
/// and both must be the expected theme's.
fn logTheme(comptime label: []const u8, comptime expect_bg: []const u8) *const fn () void {
    return struct {
        fn f() void {
            var a: [7]u8 = undefined;
            var b: [7]u8 = undefined;
            var c: [7]u8 = undefined;
            const term = runtime.getColor("background") orelse return u.log("selftest: no background", .{});
            const side = window.palette.background;
            u.log("selftest: theme[{s}]: terminal bg={s} sidebar bg={s} accent={s} light={} saved theme={s} previewing={s}", .{
                label,
                hex(term, &a),
                hex(side, &b),
                hex(window.palette.accent, &c),
                window.palette.is_light,
                runtime.settings.theme orelse "-",
                runtime.previewing() orelse "-",
            });
            check(label ++ ": terminal bg is " ++ expect_bg, std.mem.eql(u8, hex(term, &a), expect_bg));
            check(label ++ ": sidebar follows the terminal", std.mem.eql(u8, hex(term, &a), hex(side, &b)));
        }
    }.f;
}

var mark_tabs: usize = 0;
var mark_idx: usize = 0;

fn markTabs() void {
    const w = cur();
    mark_tabs = w.model.tabCount();
    mark_idx = w.model.flatIndex(w.model.active) orelse 0;
}

fn expectTabs(comptime label: []const u8, comptime delta: i32) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const now: i64 = @intCast(w.model.tabCount());
            check(label, now - @as(i64, @intCast(mark_tabs)) == delta);
            u.log("selftest: tabs before {d} after {d}", .{ mark_tabs, now });
        }
    }.f;
}

/// The new tab opens right after the tab that was active (new-tab-position default).
fn expectAfterCurrent() void {
    const w = cur();
    const idx = w.model.flatIndex(w.model.active) orelse 0;
    check("new tab opens after the current tab (new-tab-position default)", idx == mark_idx + 1);
}

fn reload() *const fn () void {
    return chord(",", 43, MOD_CMD | MOD_SHIFT);
}

fn fileHas(comptime name: []const u8, comptime needle: []const u8, comptime label: []const u8) *const fn () void {
    return struct {
        fn f() void {
            var buf: [600]u8 = undefined;
            const data = paths.readAll(gpa, path(&buf, name)) orelse "";
            defer if (data.len > 0) gpa.free(data);
            check(label, std.mem.indexOf(u8, data, needle) != null);
            u.log("selftest: {s} now reads: {s}", .{ name, std.mem.trimEnd(u8, data, "\n") });
        }
    }.f;
}

fn supportHas(comptime name: []const u8, comptime needle: []const u8, comptime label: []const u8) *const fn () void {
    return struct {
        fn f() void {
            var buf: [600]u8 = undefined;
            const p = std.fmt.bufPrintSentinel(&buf, "{s}/support/{s}", .{ dir, name }, 0) catch return;
            const data = paths.readAll(gpa, p) orelse "";
            defer if (data.len > 0) gpa.free(data);
            check(label, std.mem.indexOf(u8, data, needle) != null);
            u.log("selftest: support/{s} reads: {s}", .{ name, std.mem.trimEnd(u8, data, "\n") });
        }
    }.f;
}

// Windows other than the main one: the picker

fn mouseOn(ns: objc.Object, ty: u64, p: u.Point, clicks: i64) objc.Object {
    return u.cls("NSEvent").msgSend(objc.Object, "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:", .{
        ty, p, @as(u64, 0), @as(f64, 0), ns.getProperty(i64, "windowNumber"), @as(?*anyopaque, null), @as(i64, 0), clicks, @as(f32, if (ty == 2) 0 else 1),
    });
}

fn pickerOpened() void {
    check("picker window opened", themes.window() != null);
    u.log("selftest: picker lists {d} themes", .{themes.count()});
    check("picker lists every Ghostty theme (>= 800)", themes.count() >= 800);
}

fn pickerQuery(comptime text: []const u8) *const fn () void {
    return struct {
        fn f() void {
            themes.setQuery(text);
        }
    }.f;
}

/// A real click on the row: the mouse-up is queued first so the table's tracking loop ends.
fn pickerClick(comptime name: []const u8) *const fn () void {
    return struct {
        fn f() void {
            const w = themes.window() orelse return u.log("selftest: no picker", .{});
            const row = themes.rowOf(name) orelse return check("picker row " ++ name ++ " exists", false);
            themes.scrollTo(row);
            const p = themes.rowPoint(row) orelse return;
            u.app().msgSend(void, "activateIgnoringOtherApps:", .{true});
            w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
            u.app().msgSend(void, "postEvent:atStart:", .{ mouseOn(w, 2, p, 1).value, false });
            w.msgSend(void, "sendEvent:", .{mouseOn(w, 1, p, 1).value});
            u.log("selftest: clicked picker row {d} ({s}), selected row now {d}", .{ row, name, themes.selectedRow() });
            if (themes.selectedRow() != @as(i64, @intCast(row))) {
                // The synthetic click did not reach the table's tracking loop; select the row directly.
                u.log("selftest: the synthetic click did not select the row, using selectRowIndexes", .{});
                themes.selectRow(row);
            }
        }
    }.f;
}

fn pickerKey(comptime chars: []const u8, comptime code: u16, comptime mods: u64) *const fn () void {
    return struct {
        fn f() void {
            const w = themes.window() orelse return;
            w.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
            const down = keyEvent(w, 10, mods, chars, chars, code);
            const took = w.msgSend(bool, "performKeyEquivalent:", .{down.value});
            u.log("selftest: picker key {s} code={d} mods={x} taken={}", .{ chars, code, mods, took });
        }
    }.f;
}

fn closePicker() void {
    if (themes.window()) |w| w.msgSend(void, "performClose:", .{@as(?*anyopaque, null)});
}

fn shotPicker(comptime name: []const u8) *const fn () void {
    return struct {
        fn f() void {
            const w = themes.window() orelse return;
            var buf: [600]u8 = undefined;
            var nb: [64]u8 = undefined;
            var body: [32]u8 = undefined;
            const b = std.fmt.bufPrint(&body, "{d}\n", .{w.getProperty(i64, "windowNumber")}) catch return;
            writeFile(path(&buf, std.fmt.bufPrint(&nb, "shot-{s}", .{name}) catch return), b);
            hold_ms = 1500;
        }
    }.f;
}

// Splits

var cap: [6]ws.Id = @splat(0);

fn capPane(comptime i: usize) *const fn () void {
    return struct {
        fn f() void {
            cap[i] = cur().activePane() orelse 0;
            u.log("selftest: cap[{d}] = {d}", .{ i, cap[i] });
        }
    }.f;
}

fn frameOf(w: *Win, id: ws.Id) ?u.Rect {
    const s_ = w.surfaces.get(id) orelse return null;
    return s_.view.getProperty(u.Rect, "frame");
}

const Rel = enum { left_of, above };

fn expectRel(comptime label: []const u8, comptime a: usize, comptime rel: Rel, comptime b: usize) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const fa = frameOf(w, cap[a]) orelse return check(label, false);
            const fb = frameOf(w, cap[b]) orelse return check(label, false);
            u.log("selftest: {s}: pane {d} frame x={d:.0} y={d:.0} w={d:.0} h={d:.0}; pane {d} frame x={d:.0} y={d:.0} w={d:.0} h={d:.0}", .{ label, cap[a], fa.x, fa.y, fa.w, fa.h, cap[b], fb.x, fb.y, fb.w, fb.h });
            switch (rel) {
                .left_of => check(label, fa.x + fa.w <= fb.x + 1),
                // AppKit y grows upward, so "above" means a larger y.
                .above => check(label, fa.y >= fb.y + fb.h - 1),
            }
        }
    }.f;
}

fn expectActive(comptime label: []const u8, comptime i: usize) *const fn () void {
    return struct {
        fn f() void {
            const got = cur().activePane() orelse 0;
            u.log("selftest: {s}: active pane {d}, expected {d}", .{ label, got, cap[i] });
            check(label, got == cap[i]);
        }
    }.f;
}

fn expectLeafOrder(comptime label: []const u8) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const t_ = w.model.tab(w.model.active) orelse return;
            var leaves: std.ArrayList(ws.Id) = .empty;
            defer leaves.deinit(gpa);
            t_.panes.leaves(&leaves) catch return;
            u.log("selftest: {s}: leaves in tree order {any}, panes captured {any}", .{ label, leaves.items, cap[0..4] });
            // P1, then (P4 above P3), then P2 in reading order.
            check(label, leaves.items.len == 4 and leaves.items[0] == cap[0] and leaves.items[1] == cap[3] and leaves.items[2] == cap[2] and leaves.items[3] == cap[1]);
        }
    }.f;
}

var ratio_before: f32 = 0;

fn divDrag(comptime idx: usize, comptime dx: f64, comptime dy: f64) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const p = window.dividerPoint(w, idx) orelse return check("divider exists", false);
            ratio_before = window.dividerRatio(w, idx) orelse 0;
            u.app().msgSend(void, "activateIgnoringOtherApps:", .{true});
            w.ns.msgSend(void, "makeKeyAndOrderFront:", .{@as(?*anyopaque, null)});
            const to = u.Point{ .x = p.x + dx, .y = p.y + dy };
            w.ns.msgSend(void, "sendEvent:", .{mouseOn(w.ns, 1, p, 1).value});
            w.ns.msgSend(void, "sendEvent:", .{mouseOn(w.ns, 6, .{ .x = (p.x + to.x) / 2, .y = (p.y + to.y) / 2 }, 1).value});
            w.ns.msgSend(void, "sendEvent:", .{mouseOn(w.ns, 6, to, 1).value});
            w.ns.msgSend(void, "sendEvent:", .{mouseOn(w.ns, 2, to, 1).value});
            u.log("selftest: divider {d} dragged by dx={d:.0} dy={d:.0} from window point {d:.0},{d:.0}", .{ idx, dx, dy, p.x, p.y });
        }
    }.f;
}

fn expectRatio(comptime idx: usize, comptime grows: bool) *const fn () void {
    return struct {
        fn f() void {
            const w = cur();
            const now = window.dividerRatio(w, idx) orelse 0;
            u.log("selftest: divider {d} ratio {d:.3} -> {d:.3}", .{ idx, ratio_before, now });
            const moved = if (grows) now > ratio_before + 0.02 else now < ratio_before - 0.02;
            check("divider drag changes the ratio", moved);
        }
    }.f;
}

fn saveRatios() void {
    const w = cur();
    var buf: [600]u8 = undefined;
    var body: [64]u8 = undefined;
    const t_ = std.fmt.bufPrint(&body, "{d:.4} {d:.4}\n", .{ window.dividerRatio(w, 0) orelse 0, window.dividerRatio(w, 2) orelse 0 }) catch return;
    writeFile(path(&buf, "divider-ratios.txt"), t_);
    u.log("selftest: ratios before quit: {s}", .{std.mem.trimEnd(u8, t_, "\n")});
}

fn checkRatios() void {
    const w = cur();
    var buf: [600]u8 = undefined;
    const data = paths.readAll(gpa, path(&buf, "divider-ratios.txt")) orelse return check("ratios file exists", false);
    defer gpa.free(data);
    var it = std.mem.tokenizeAny(u8, data, " \n");
    const a = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
    const b = std.fmt.parseFloat(f32, it.next() orelse "0") catch 0;
    const na = window.dividerRatio(w, 0) orelse 0;
    const nb = window.dividerRatio(w, 2) orelse 0;
    u.log("selftest: ratios saved {d:.4} {d:.4}, after relaunch {d:.4} {d:.4}", .{ a, b, na, nb });
    check("divider ratios survive relaunch", @abs(a - na) < 0.002 and @abs(b - nb) < 0.002 and @abs(a - 0.5) > 0.02);
}

fn finishC() void {
    var buf: [600]u8 = undefined;
    writeFile(path(&buf, "done-c"), "1\n");
    u.log("selftest: mode c done, quitting through Cmd+Q", .{});
    appKey("q", 12, MOD_CMD);
}

fn finishD() void {
    var buf: [600]u8 = undefined;
    writeFile(path(&buf, "done-d"), "1\n");
    u.log("selftest: mode d done", .{});
}

const steps_c = [_]Step{
    s(3500, initial),
    s(100, logTheme("start", "#282a36")),
    s(300, shot("3-theme-dracula")),
    // Check 1: change the Ghostty config, reload through the key table (Cmd+Shift+,).
    s(300, cfgFile("ghostty-config", "theme = Catppuccin Latte\nkeybind = ctrl+shift+x=text:echo gb-ok >> \"$MEOWTERM_SELFTEST/ghostty-bound.txt\"\\x0d\nkeybind = ctrl+alt+h=new_split:left\nkeybind = ctrl+alt+k=new_split:up\nkeybind = ctrl+alt+left=goto_split:left\nkeybind = ctrl+alt+right=goto_split:right\nkeybind = ctrl+alt+up=goto_split:up\nkeybind = ctrl+alt+down=goto_split:down\n")),
    s(100, reload()),
    s(1500, logTheme("check1 after reload", "#eff1f5")),
    s(300, shot("3-theme-latte")),
    // Check 2: bad lines in both files. The app keeps running and a shell still takes input.
    s(300, cfgAppend("ghostty-config", "this-is-not-a-key = 1\n")),
    s(100, cfgAppend("meowterm-config", "bogus-key = 1\nsidebar-width = abc\nkeybind = cmd+q=explode\n")),
    s(100, reload()),
    s(1500, logTheme("check2 after bad lines", "#eff1f5")),
    s(300, focusCheck),
    s(900, dump),
    // Check 3: rebind new_tab to Cmd+Y. Cmd+T stops, Cmd+Y works, a Ghostty-only key still works.
    s(300, cfgAppend("meowterm-config", "keybind = cmd+y=new_tab\n")),
    s(100, reload()),
    s(1200, markTabs),
    s(100, chord("t", 17, MOD_CMD)),
    s(1200, expectTabs("check3: old key Cmd+T makes no tab", 0)),
    s(300, markTabs),
    s(100, chord("y", 16, MOD_CMD)),
    s(1500, expectTabs("check3: new key Cmd+Y makes a tab", 1)),
    s(100, expectAfterCurrent),
    s(300, chord("x", 7, MOD_CTRL | MOD_SHIFT)),
    s(1200, fileHas("ghostty-bound.txt", "gb-ok", "check3: a Ghostty-only binding still works")),
    // N1, N2: a bell and an OSC 9 notification in a tab that is not in front.
    s(300, cfgAppend("meowterm-config", "notify-sound = Ping\nnotify-dock-bounce = true\n")),
    s(100, reload()),
    s(1200, typeLine("sleep 2; printf '\\a'; sleep 1; printf '\\e]9;note\\a'")),
    s(300, chord("1", 18, MOD_CMD)),
    s(5500, dump),
    s(100, cfgAppend("meowterm-config", "notify-sound = none\nnotify-dock-bounce = false\n")),
    s(100, reload()),
    s(1200, chord("2", 19, MOD_CMD)),
    s(600, typeLine("sleep 2; printf '\\a'")),
    s(300, chord("1", 18, MOD_CMD)),
    s(4000, dump),
    // Theme picker. Latte is the Ghostty config's theme; the picker previews Nord on top of it.
    s(300, chord(",", 43, MOD_CMD)),
    s(1500, pickerOpened),
    s(300, pickerQuery("Nord")),
    s(500, pickerClick("Nord")),
    s(2000, logTheme("picker preview Nord", "#2e3440")),
    s(300, shot("3-picker-preview")),
    s(100, shotPicker("3-picker-window")),
    s(100, supportHas("theme-preview.conf", "theme = Nord", "preview goes to theme-preview.conf, not to a saved file")),
    s(300, pickerKey("r", 15, MOD_CMD)),
    s(1800, logTheme("picker revert", "#eff1f5")),
    s(300, pickerClick("Nord")),
    s(2000, logTheme("picker preview Nord again", "#2e3440")),
    s(300, pickerKey("s", 1, MOD_CMD)),
    s(1800, logTheme("picker saved Nord", "#2e3440")),
    s(100, fileHas("meowterm-config", "theme = Nord", "Save writes theme = Nord to the MeowTerm config")),
    s(100, supportHas("theme.conf", "theme = Nord", "Save regenerates theme.conf")),
    s(100, fileHas("ghostty-config", "Catppuccin Latte", "the Ghostty config is untouched")),
    s(300, pickerQuery("Dracula+")),
    s(500, pickerClick("Dracula+")),
    s(2000, logTheme("picker preview Dracula+", "#212121")),
    s(300, closePicker),
    s(1800, logTheme("close without Save reverts to saved Nord", "#2e3440")),
    // Splits: a new tab, a right split, a left split, an up split, then directional moves.
    s(300, chord("y", 16, MOD_CMD)),
    s(1800, capPane(0)),
    s(100, chord("d", 2, MOD_CMD)),
    s(1500, capPane(1)),
    s(100, expectRel("NEW_SPLIT right: pane 2 is right of pane 1", 0, .left_of, 1)),
    s(300, chord("h", 4, MOD_CTRL | MOD_ALT)),
    s(1500, capPane(2)),
    s(100, expectRel("NEW_SPLIT left: new pane is left of the focused pane", 2, .left_of, 1)),
    s(100, expectRel("NEW_SPLIT left: new pane sits between", 0, .left_of, 2)),
    s(300, chord("k", 40, MOD_CTRL | MOD_ALT)),
    s(1500, capPane(3)),
    s(100, expectRel("NEW_SPLIT up: new pane is above the focused pane", 3, .above, 2)),
    s(100, expectLeafOrder("tree order after left and up splits")),
    s(300, chord("\u{F701}", 125, MOD_CTRL | MOD_ALT)),
    s(900, expectActive("GOTO_SPLIT down from the upper pane", 2)),
    s(300, chord("\u{F702}", 123, MOD_CTRL | MOD_ALT)),
    s(900, expectActive("GOTO_SPLIT left goes to the left column", 0)),
    s(300, chord("\u{F703}", 124, MOD_CTRL | MOD_ALT)),
    s(900, expectActive("GOTO_SPLIT right from a tall left pane picks the top neighbour", 3)),
    s(300, chord("\u{F703}", 124, MOD_CTRL | MOD_ALT)),
    s(900, expectActive("GOTO_SPLIT right again reaches the right pane", 1)),
    s(300, chord("\u{F700}", 126, MOD_CTRL | MOD_ALT)),
    s(900, expectActive("GOTO_SPLIT up with nothing above stays put", 1)),
    s(100, shot("3-splits")),
    // Divider drags: the first (vertical line, left column) to the right, the third (horizontal line) down.
    s(300, divDrag(0, 140, 0)),
    s(900, expectRatio(0, true)),
    s(100, divDrag(2, 0, -40)),
    s(900, expectRatio(2, true)),
    s(100, shot("3-divider-dragged")),
    s(100, saveRatios),
    s(300, finishC),
};

const steps_d = [_]Step{
    s(4500, dump),
    s(100, logTheme("relaunch: saved Nord survives", "#2e3440")),
    s(100, shot("3-relaunch")),
    s(100, supportHas("theme.conf", "theme = Nord", "theme.conf after relaunch")),
    s(300, checkRatios),
    s(300, finishD),
};
