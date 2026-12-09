//! Which keys a window-scoped key mode (resize mode) may take: only its own window, and only on the tab it started on.
const std = @import("std");

pub fn applies(mode_win: u64, mode_tab: usize, key_win: u64, cur_tab: usize) bool {
    return mode_win != 0 and mode_win == key_win and mode_tab == cur_tab;
}

test "a key from another window or tab is not for the mode" {
    try std.testing.expect(applies(3, 1, 3, 1));
    try std.testing.expect(!applies(3, 1, 4, 1));
    try std.testing.expect(!applies(3, 1, 3, 2));
    try std.testing.expect(!applies(0, 0, 0, 0));
}
