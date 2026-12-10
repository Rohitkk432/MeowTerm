//! Resize mode (round 2, 3l-A). Opt+Cmd+R starts it: the arrow keys move the divider of the focused pane's nearest split
//! (the key's own direction), Esc or Return leaves, and so does any other key, a tab change or another window taking focus. While it runs the
//! title row shows "RESIZE · arrows move the divider · Esc to leave". It has no timer.
const std = @import("std");
const window = @import("window.zig");
const titlerow = @import("titlerow.zig");
const runtime = @import("../ghostty/runtime.zig");
const panes = @import("../model/panes.zig");
const modegate = @import("../model/modegate.zig");

var win_uid: u64 = 0;
var mode_tab: usize = 0;
const step: f32 = 0.04;

pub fn active() bool {
    return win_uid != 0;
}

/// The label the title row (and the status bar, when on) draws, or null when no mode is on.
pub fn label(w: *window.Win) ?[]const u8 {
    return if (win_uid == w.uid) "RESIZE \u{b7} arrows move the divider \u{b7} Esc to leave" else null;
}

/// Shorter hint for a narrow title row.
pub const label_short = "RESIZE \u{b7} Esc to leave";

pub fn toggle(w: *window.Win) void {
    if (win_uid == w.uid) return leave();
    if (!runtime.settings.resize_mode) return;
    // The hint must be visible, or arrows would move dividers with Esc unannounced: the title row draws it with the calm title,
    // the status bar when it is on.
    if (!titlerow.hintVisible()) return;
    leave();
    win_uid = w.uid;
    mode_tab = w.model.active;
    titlerow.redraw(w);
}

/// Called when a window's model changed or a window became key: leaves when the tab changed or another window took focus.
pub fn follow(w: *window.Win) void {
    if (win_uid == 0) return;
    if (win_uid == w.uid and w.model.active != mode_tab) leave();
}

pub fn ownedBy(w: *window.Win) bool {
    return win_uid == w.uid;
}

pub fn leave() void {
    const old = win_uid;
    win_uid = 0;
    if (old != 0) if (window.byUid(old)) |w| titlerow.redraw(w);
}

/// A key while the mode is on: `code` is the macOS key code. True when the key was used (the shell never sees it).
pub fn key(code: u16, key_win: u64) bool {
    const w = window.byUid(win_uid) orelse {
        win_uid = 0;
        return false;
    };
    // The setting was turned off while the mode ran: end it, keys go to the shell.
    if (!runtime.settings.resize_mode) {
        leave();
        return false;
    }
    // A key typed in another window, or after a tab change, is not ours: the mode ends on a tab change and keys elsewhere pass.
    if (!modegate.applies(win_uid, mode_tab, key_win, w.model.active)) {
        if (win_uid == key_win) leave();
        return false;
    }
    const dir: ?struct { d: panes.Dir, delta: f32 } = switch (code) {
        123 => .{ .d = .horizontal, .delta = -step }, // left
        124 => .{ .d = .horizontal, .delta = step }, // right
        125 => .{ .d = .vertical, .delta = step }, // down
        126 => .{ .d = .vertical, .delta = -step }, // up
        else => null,
    };
    if (dir) |x| {
        const t = w.model.tab(w.model.active) orelse return true;
        if (t.panes.resizeBy(t.active_pane, x.d, x.delta)) window.changed(w);
        return true;
    }
    leave();
    // Esc and Return only leave; any other key leaves and goes on to the shell.
    return code == 53 or code == 36;
}
