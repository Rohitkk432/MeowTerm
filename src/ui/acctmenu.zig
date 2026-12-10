//! "Move Session to Account..." and "Switch Account" on a Claude tab's menus (sidebar row, tab strip, agent bar). The menus
//! only list the logins; the question, the restart and the new tab are agent/manager.zig's (`moveToAccount`, `switchToAccount`).
const std = @import("std");
const overlay = @import("overlay.zig");
const manager = @import("../agent/manager.zig");
const acctswitch = @import("../agent/acctswitch.zig");
const runtime = @import("../ghostty/runtime.zig");
const ws = @import("../model/workspace.zig");
const window = @import("window.zig");

const Win = window.Win;

/// Room for the logins in one menu: your own and up to eight more.
pub const span: i64 = 16;

/// Adds the entries the tab's state and the settings allow, none when there is no other login. Tags: `move_base + k` and
/// `switch_base + k` for login `k` of `manager.accountTargets()`.
pub fn append(a: std.mem.Allocator, out: *std.ArrayList(overlay.Item), w: *Win, tab: ws.Id, move_base: i64, switch_base: i64) !void {
    const e = manager.entryOfTab(w, tab) orelse return;
    const t = manager.accountTabState(e) orelse return;
    const c = &runtime.settings;
    if (!c.account_move and !c.account_switch) return;
    const ts = manager.accountTargets();
    if (ts.len < 2) return;
    if (c.account_move and acctswitch.moveOffered(t)) {
        const kids = try a.alloc(overlay.Item, ts.len);
        for (ts, 0..) |*x, k| {
            const cur = manager.accountIsCurrent(e, x);
            kids[k] = .{ .title = x.nameText(), .tag = move_base + @as(i64, @intCast(k)), .checked = cur, .enabled = !cur };
        }
        try out.append(a, .{ .title = if (t.working) "Move Session to Account (after this turn)" else "Move Session to Account\u{2026}", .children = kids, .enabled = !t.working and !t.busy_job });
    }
    if (c.account_switch and acctswitch.switchOffered(t)) {
        const kids = try a.alloc(overlay.Item, ts.len);
        for (ts, 0..) |*x, k| kids[k] = .{ .title = x.nameText(), .tag = switch_base + @as(i64, @intCast(k)), .checked = manager.accountIsCurrent(e, x) };
        try out.append(a, .{ .title = "Switch Account", .children = kids });
    }
}

/// Runs a pick made from those entries; false when `tag` is not one of them.
pub fn pick(w: *Win, tab: ws.Id, tag: i64, move_base: i64, switch_base: i64) bool {
    if (tag >= move_base and tag < move_base + span) {
        manager.moveToAccount(w, tab, @intCast(tag - move_base));
        return true;
    }
    if (tag >= switch_base and tag < switch_base + span) {
        manager.switchToAccount(w, tab, @intCast(tag - switch_base));
        return true;
    }
    return false;
}
