//! Provider logos (copied from the reference design's `Logos.swift`) are SVG files in the app bundle:
//! `Resources/logo-claude.svg`, `logo-kiro.svg` and `logo-codex.svg`. Claude's keeps its own colour. Kiro's
//! is a template that uses `currentColor`, which is replaced by the tint before the SVG is loaded.
const std = @import("std");

pub const Provider = enum {
    claude,
    kiro,
    codex,

    pub fn file(self: Provider) []const u8 {
        return switch (self) {
            .claude => "logo-claude.svg",
            .kiro => "logo-kiro.svg",
            .codex => "logo-codex.svg",
        };
    }

    pub fn isTemplate(self: Provider) bool {
        return self != .claude;
    }
};

/// `svg` with every `currentColor` replaced by `#rrggbb`. Memory from `a`.
pub fn tinted(a: std.mem.Allocator, svg: []const u8, r: u8, g: u8, b: u8) ![]u8 {
    var hex: [7]u8 = undefined;
    _ = std.fmt.bufPrint(&hex, "#{x:0>2}{x:0>2}{x:0>2}", .{ r, g, b }) catch unreachable;
    return std.mem.replaceOwned(u8, a, svg, "currentColor", &hex);
}

test "currentColor is replaced everywhere, a coloured logo is left alone" {
    const t = try tinted(std.testing.allocator, "<svg fill=\"currentColor\"><path fill=\"currentColor\"/></svg>", 0xAB, 0x0C, 0xFF);
    defer std.testing.allocator.free(t);
    try std.testing.expectEqualStrings("<svg fill=\"#ab0cff\"><path fill=\"#ab0cff\"/></svg>", t);
    const same = try tinted(std.testing.allocator, "<svg fill=\"#D97757\"/>", 1, 2, 3);
    defer std.testing.allocator.free(same);
    try std.testing.expectEqualStrings("<svg fill=\"#D97757\"/>", same);
    try std.testing.expect(Provider.kiro.isTemplate() and !Provider.claude.isTemplate());
}
