//! "Continue this chat with another account" and "Switch account for this tab" on a Claude tab's menus (sidebar row, tab strip,
//! agent-bar chip), and the login sub-list that History's "Open this chat with another account" reuses. The menus only list
//! the logins; the question, the restart and the new tab are agent/manager.zig's (`moveToAccount`, `switchToAccount`,
//! `openChatAs`). Entries show only with two or more logins, an eligible tab and the surface's own switch (`acct-entry-*`).
const std = @import("std");
const overlay = @import("overlay.zig");
const manager = @import("../agent/manager.zig");
const acctswitch = @import("../agent/acctswitch.zig");
const runtime = @import("../ghostty/runtime.zig");
const ws = @import("../model/workspace.zig");
const window = @import("window.zig");

const Win = window.Win;
pub const Surface = acctswitch.Surface;

/// Room for the logins in one menu: your own and up to eight more.
pub const span: i64 = 16;

/// Adds the entries the tab's state and the settings allow, none when there is no other login. Tags: `move_base + k` and
/// `switch_base + k` for login `k` of `manager.accountTargets()`. While the agent works the other logins are listed but
/// disabled ("name - after this turn") with a footer line; nothing queues.
pub fn append(a: std.mem.Allocator, out: *std.ArrayList(overlay.Item), w: *Win, tab: ws.Id, move_base: i64, switch_base: i64, surface: Surface) !void {
    const e = manager.entryOfTab(w, tab) orelse return;
    const t = manager.accountTabState(e) orelse return;
    const c = &runtime.settings;
    if (!acctswitch.surfaceOn(c, surface)) return;
    if (!c.account_move and !c.account_switch) return;
    const ts = manager.accountTargets();
    if (!acctswitch.entriesOffered(ts.len)) return;
    if (c.account_move and acctswitch.moveOffered(t)) {
        const busy = t.working or t.busy_job;
        const extra: usize = if (t.working) 2 else 0;
        const kids = try a.alloc(overlay.Item, ts.len + extra);
        for (ts, 0..) |*x, k| {
            const cur = manager.accountIsCurrent(e, x);
            var title: []const u8 = x.nameText();
            if (busy and !cur) {
                const lb = try a.alloc(u8, 64);
                title = acctswitch.afterTurnLabel(lb, x.nameText());
            }
            kids[k] = .{ .title = title, .tag = move_base + @as(i64, @intCast(k)), .checked = cur, .enabled = !cur and !busy };
        }
        if (t.working) {
            kids[ts.len] = .{ .rule = true };
            kids[ts.len + 1] = .{ .title = acctswitch.idle_note, .enabled = false };
        }
        try out.append(a, .{ .title = acctswitch.continue_entry, .children = kids });
    }
    if (c.account_switch and acctswitch.switchOffered(t)) {
        const kids = try a.alloc(overlay.Item, ts.len);
        for (ts, 0..) |*x, k| kids[k] = .{ .title = x.nameText(), .tag = switch_base + @as(i64, @intCast(k)), .checked = manager.accountIsCurrent(e, x) };
        try out.append(a, .{ .title = acctswitch.switch_entry, .children = kids });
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
