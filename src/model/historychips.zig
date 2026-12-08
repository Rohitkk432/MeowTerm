//! Which filter chips the History panel row shows. Pure, so a unit test can check the count against
//! the buffers the UI keeps (a 4-slot buffer once overflowed when Codex was on and wrote a fifth chip).
const std = @import("std");

pub const Kind = enum { scope_this, scope_all, prov_claude, prov_kiro, prov_codex };

/// Most chips the panel row can hold: this folder, all, Claude, Kiro, Codex.
pub const max_panel = 5;

/// Fills `out` with the chips for the enabled agents and returns how many it wrote. Claude and Kiro
/// always have a chip; Codex only once it is switched on.
pub fn panelKinds(codex_on: bool, out: *[max_panel]Kind) usize {
    const all = [max_panel]Kind{ .scope_this, .scope_all, .prov_claude, .prov_kiro, .prov_codex };
    const n: usize = if (codex_on) max_panel else max_panel - 1;
    @memcpy(out[0..n], all[0..n]);
    return n;
}

/// The text on a panel chip, kept next to the kind so the two cannot drift apart.
pub fn label(k: Kind) []const u8 {
    return switch (k) {
        .scope_this => "This folder",
        .scope_all => "All",
        .prov_claude => "Claude",
        .prov_kiro => "Kiro",
        .prov_codex => "Codex",
    };
}

test "panel chips fit the buffer with Claude, Kiro and Codex on" {
    var buf: [max_panel]Kind = undefined;
    const n = panelKinds(true, &buf);
    try std.testing.expectEqual(@as(usize, 5), n);
    try std.testing.expectEqual(Kind.prov_claude, buf[2]);
    try std.testing.expectEqual(Kind.prov_kiro, buf[3]);
    try std.testing.expectEqual(Kind.prov_codex, buf[4]);
}

test "panel chips omit Codex when it is off" {
    var buf: [max_panel]Kind = undefined;
    try std.testing.expectEqual(@as(usize, 4), panelKinds(false, &buf));
    try std.testing.expectEqual(Kind.prov_kiro, buf[3]);
}

test "every panel chip has its own label" {
    try std.testing.expectEqualStrings("Codex", label(.prov_codex));
    try std.testing.expectEqualStrings("This folder", label(.scope_this));
}
