//! The terminal's context menu and "Send selection to an agent". Right-click (when no terminal program has
//! taken the mouse) or ⇧⌘Return opens a menu: Copy, Paste, Select All and "Send selection to…", which lists the
//! agent tabs by name and state. The text goes into that agent's prompt as a paste and is never sent: the
//! person presses Return. The agent tab's row flashes; the tab is selected only when Option is held on the
//! click. An agent that works or waits for an answer is greyed out, and a prompt that is not a clean place for a
//! paste refuses with a reason (agent/control.zig `pastePlan`).
const std = @import("std");
const u = @import("../app/objc_util.zig");
const objc = u.objc;
const window = @import("window.zig");
const overlay = @import("overlay.zig");
const manager = @import("../agent/manager.zig");
const st = @import("../agent/state.zig");
const surface_view = @import("../ghostty/surface_view.zig");
const Win = window.Win;
const Surface = surface_view.Surface;
const gpa = std.heap.c_allocator;

const T_COPY: i64 = 1;
const T_PASTE: i64 = 2;
const T_ALL: i64 = 3;
const T_SEND: i64 = 100;
const max_targets = 24;

var pending: ?[]u8 = null;
var targets: [max_targets]manager.Target = undefined;
var n_targets: usize = 0;
var src_uid: u64 = 0;
var src_pane: u64 = 0;

fn stateWord(s: st.RowState) []const u8 {
    return switch (s) {
        .needs_you => "needs you",
        .working => "working",
        .idle => "idle",
        .unknown => "",
    };
}

/// The menu at `p` (a point of the terminal's view).
pub fn showAt(surf: *Surface, p: u.Point) void {
    const w: *Win = @ptrCast(@alignCast(surf.owner orelse return));
    if (w.dead) return;
    if (pending) |t| gpa.free(t);
    pending = surf.readSelection(gpa);
    const has_sel = pending != null;
    src_uid = w.uid;
    src_pane = surf.pane;
    var all: [max_targets]manager.Target = undefined;
    const found = manager.agentTargets(w.uid, &all);
    n_targets = 0;
    for (all[0..found]) |t| {
        // Not the terminal the text comes from.
        if (t.uid == w.uid and t.pane == surf.pane) continue;
        targets[n_targets] = t;
        n_targets += 1;
    }
    var kids: [max_targets]overlay.Item = undefined;
    for (targets[0..n_targets], 0..) |*t, i| {
        kids[i] = .{ .title = t.title(), .key = stateWord(t.state), .tag = T_SEND + @as(i64, @intCast(i)), .enabled = has_sel and (t.state == .idle or t.state == .unknown) };
    }
    var none = [_]overlay.Item{.{ .title = "No agent tabs", .enabled = false }};
    const children: []const overlay.Item = if (n_targets == 0) &none else kids[0..n_targets];
    const items = [_]overlay.Item{
        .{ .title = "Copy", .key = "\u{2318}C", .tag = T_COPY, .enabled = has_sel },
        .{ .title = "Paste", .key = "\u{2318}V", .tag = T_PASTE },
        .{ .title = "Select All", .key = "\u{2318}A", .tag = T_ALL },
        .{ .rule = true },
        .{ .title = "Send selection to\u{2026}", .enabled = has_sel, .children = children },
    };
    overlay.showMenu(w.ns, surf.view, p, &items, null, picked);
}

/// ⇧⌘Return: the same menu for the active terminal, near its top left. Says so when nothing is selected.
pub fn showForActive(w: *Win) void {
    const pane = w.activePane() orelse return;
    const surf = w.surfaces.get(pane) orelse return;
    if (!surf.hasSelection()) return overlay.alert(w.ns, "Nothing selected", "Select text in the terminal first, then choose where to send it.");
    const b = surf.view.getProperty(u.Rect, "bounds");
    showAt(surf, .{ .x = 24, .y = b.h - 24 });
}

fn picked(_: ?*anyopaque, tag: i64) void {
    const w = window.byUid(src_uid) orelse return;
    const surf = w.surfaces.get(src_pane) orelse return;
    if (!surface_view.isLive(surf)) return;
    switch (tag) {
        T_COPY => surf.perform("copy_to_clipboard"),
        T_PASTE => surf.perform("paste_from_clipboard"),
        T_ALL => surf.perform("select_all"),
        else => {
            if (tag < T_SEND or tag >= T_SEND + @as(i64, @intCast(n_targets))) return;
            const text = pending orelse return;
            const option = u.cls("NSEvent").msgSend(u64, "modifierFlags", .{}) & (1 << 19) != 0;
            if (manager.sendTo(targets[@intCast(tag - T_SEND)], text, option)) |why| overlay.alert(w.ns, "Not sent", why);
        },
    }
}
