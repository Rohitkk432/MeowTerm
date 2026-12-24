//! The caption above a pane of a split: whether it shows. Pure, so the rule is tested without a window.
const std = @import("std");
const config = @import("../app/config.zig");

/// A caption shows when the setting asks for it, the tab holds enough panes and is tall enough.
pub fn wanted(mode: config.PaneCaptions, pane_count: usize, tab_h: f64, min_tab_h: f64) bool {
    if (tab_h < min_tab_h) return false;
    return switch (mode) {
        .off => false,
        .splits => pane_count >= 2,
        .always => pane_count >= 1,
    };
}

test "captions show by mode, pane count and tab height" {
    try std.testing.expect(!wanted(.off, 3, 600, 320));
    try std.testing.expect(!wanted(.splits, 1, 600, 320));
    try std.testing.expect(wanted(.splits, 2, 600, 320));
    try std.testing.expect(wanted(.always, 1, 600, 320));
    try std.testing.expect(!wanted(.splits, 2, 300, 320));
}
