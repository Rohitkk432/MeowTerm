//! "Continue this chat as…" and "New tab as…" on a Claude tab's menus (sidebar row, tab strip, the login name in the agent
//! bar). The menus only list the logins; the question, the restart and the new tab are agent/manager.zig's (`moveToAccount`,
//! `switchToAccount`). Entries show with two or more logins and "Offer to move chats between logins" on.
const std = @import("std");
const overlay = @import("overlay.zig");
const manager = @import("../agent/manager.zig");
const acctswitch = @import("../agent/acctswitch.zig");
const runtime = @import("../ghostty/runtime.zig");
const ws = @import("../model/workspace.zig");
const window = @import("window.zig");

const Win = window.Win;
pub const Surface = acctswitch.Surface;

/// Room for the logins in one menu: your own and up to eight more, and the usage entry at the end.
pub const span: i64 = 16;
const usage_at: i64 = span - 1;

/// Adds the entries, none when there is no other login. Tags: `move_base + k` and `switch_base + k` for login `k` of
/// `manager.accountTargets()`. With one other login each entry names it; with more, each opens a list. While Claude works a
/// chat cannot move: the entry is grey and says why. Nothing queues.
pub fn append(a: std.mem.Allocator, out: *std.ArrayList(overlay.Item), w: *Win, tab: ws.Id, move_base: i64, switch_base: i64, surface: Surface) !void {
    const e = manager.entryOfTab(w, tab) orelse return;
    const t = manager.accountTabState(e) orelse return;
    const c = &runtime.settings;
    if (!acctswitch.surfaceOn(c, surface) or !(c.account_move or c.account_switch)) return;
    const ts = manager.accountTargets();
    if (!acctswitch.entriesOffered(ts.len)) return;
    var move: std.ArrayList(overlay.Item) = .empty;
    var fresh: std.ArrayList(overlay.Item) = .empty;
    const idle = !t.working and !t.busy_job;
    const note = if (idle) "" else acctswitch.idle_note;
    const one = ts.len == 2;
    for (ts, 0..) |*x, k| {
        const cur = manager.accountIsCurrent(e, x);
        const name = try a.dupe(u8, x.nameText());
        if (cur) {
            if (surface == .agentbar) try out.append(a, .{ .title = try std.fmt.allocPrint(a, "This tab uses \u{201c}{s}\u{201d}", .{name}), .enabled = false });
            continue;
        }
        const n: i64 = @intCast(k);
        try move.append(a, .{ .title = if (one) acctswitch.continueEntry(try a.alloc(u8, 96), name) else name, .tag = move_base + n, .enabled = idle, .note = if (one) note else "", .glyph = if (one) "arrow.triangle.swap" else "" });
        try fresh.append(a, .{ .title = if (one) acctswitch.newTabEntry(try a.alloc(u8, 96), name) else name, .tag = switch_base + n, .glyph = if (one) "plus" else "" });
    }
    if (one) {
        if (c.account_move and acctswitch.moveOffered(t)) try out.appendSlice(a, move.items);
        if (c.account_switch) try out.appendSlice(a, fresh.items);
    } else {
        if (c.account_move and acctswitch.moveOffered(t)) try out.append(a, .{ .title = "Continue this chat as", .children = move.items, .enabled = idle, .note = note, .glyph = "arrow.triangle.swap" });
        if (c.account_switch) try out.append(a, .{ .title = "New tab as", .children = fresh.items, .glyph = "plus" });
    }
    if (surface != .agentbar) return;
    try out.append(a, .{ .rule = true });
    try out.append(a, .{ .title = "Usage of all logins", .tag = move_base + usage_at, .glyph = "gauge.with.dots.needle.33percent" });
}

/// Runs a pick made from those entries; false when `tag` is not one of them.
pub fn pick(w: *Win, tab: ws.Id, tag: i64, move_base: i64, switch_base: i64) bool {
    if (tag == move_base + usage_at) {
        const e = manager.entryOfTab(w, tab) orelse return true;
        @import("usageui.zig").show(w, manager.slotOfEntry(e));
        return true;
    }
    if (tag >= move_base and tag < move_base + usage_at) {
        manager.moveToAccount(w, tab, @intCast(tag - move_base));
        return true;
    }
    if (tag >= switch_base and tag < switch_base + span) {
        manager.switchToAccount(w, tab, @intCast(tag - switch_base));
        return true;
    }
    return false;
}
