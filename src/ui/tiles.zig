//! I1: brand tiles, Rex-style. A rounded square in a solid brand colour with a white glyph for an agent; a quiet tile in
//! the theme's raised colour for a shell, a program, a file or a board. Colours are fixed here so a tile reads the same
//! on every theme.
const std = @import("std");
const u = @import("../app/objc_util.zig");
const theme = @import("theme.zig");
const draw = @import("draw.zig");
const look = @import("look.zig");
const logos = @import("../app/logos.zig");

pub const Kind = enum { claude, kiro, codex, other };

/// Brand fill of an agent tile. White on each reads at 3:1 or better (a graphic, not body text).
pub fn brandFill(k: Kind) theme.Color {
    return switch (k) {
        .claude => theme.Color.rgb(0xc4, 0x62, 0x3f),
        .kiro => theme.Color.rgb(0x7b, 0x52, 0xe0),
        .codex => theme.Color.rgb(0x0e, 0x7f, 0x63),
        .other => theme.Color.rgb(0x39, 0x40, 0x56),
    };
}

/// Claude's tile with the redrawn marks: the real Claude mark (assets/logos/claude.svg) in its own orange on cream.
const claude_cream = theme.Color.rgb(0xf3, 0xed, 0xe4);

/// An agent tile: `size` points square, centred on (cx, cy), the logo in white. `marks` is the "tile-marks" setting: the
/// real Claude mark and a larger Kiro ghost; the plain asterisk glyph when off or when the logo file is not bundled.
pub fn agent(k: Kind, cx: f64, cy: f64, size: f64, marks: bool) void {
    const white = theme.Color.rgb(0xff, 0xff, 0xff);
    const r = u.Rect{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size };
    if (marks and k == .claude) {
        draw.fillRound(r, size * 0.27, claude_cream, 1);
        // The cream tile needs an edge on a light sidebar.
        if (@import("window.zig").palette.is_light) draw.strokeRound(r, size * 0.27, theme.Color.rgb(90, 50, 20), 0.13, 1);
        // The Claude mark is not a template: it keeps its own orange, so the colour argument has no effect here.
        if (draw.providerLogo(.claude, cx, cy, size * 0.6, claude_cream)) return;
    }
    draw.fillRound(r, size * 0.27, brandFill(k), 1);
    if (marks and k == .kiro and draw.providerLogo(.kiro, cx, cy, size * 0.64, white)) return;
    switch (k) {
        // Claude's own logo is orange: on its tile the asterisk is set as a glyph in white.
        .claude => {
            const fs = size * 0.62;
            const tw = draw.textWidth("\u{2733}", fs, .bold);
            draw.textMid("\u{2733}", cx - tw / 2, cy, tw + 2, fs, white, .bold);
        },
        .kiro => _ = draw.providerLogo(.kiro, cx, cy, size * 0.58, white),
        .codex => _ = draw.providerLogo(.codex, cx, cy, size * 0.58, white),
        .other => {},
    }
}

/// A quiet tile with a symbol: a shell, a program, a file, a board.
pub fn symbol(name: [:0]const u8, cx: f64, cy: f64, size: f64, pal: theme.Palette) void {
    const r = u.Rect{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size };
    draw.fillRound(r, size * 0.27, pal.surface_raised, 1);
    draw.symbolAt(name, cx, cy, size * 0.5, look.weight.regular, pal.text, 1);
}

/// The fill of a program tile by its SF Symbol (agent/program.zig), or null for the quiet tile.
pub fn programFill(symbol_name: []const u8) ?theme.Color {
    const map = [_]struct { sym: []const u8, rgb: u24 }{
        .{ .sym = "square.and.pencil", .rgb = 0x2f8f4e },
        .{ .sym = "shippingbox", .rgb = 0x1f6fe0 },
        .{ .sym = "arrow.triangle.branch", .rgb = 0xd9482b },
        .{ .sym = "hexagon", .rgb = 0x3c873a },
        .{ .sym = "chevron.left.forwardslash.chevron.right", .rgb = 0x3b6fa0 },
        .{ .sym = "network", .rgb = 0x455a73 },
        .{ .sym = "chart.bar", .rgb = 0x2a7f8f },
        .{ .sym = "book", .rgb = 0x8a6d3b },
        .{ .sym = "gearshape.2", .rgb = 0x326ce5 },
        .{ .sym = "hammer", .rgb = 0x8a5a2b },
        .{ .sym = "rectangle.split.3x1", .rgb = 0x2d8a4e },
        .{ .sym = "cylinder", .rgb = 0x336791 },
    };
    for (map) |m| if (std.mem.eql(u8, m.sym, symbol_name)) return theme.Color.rgb(@intCast(m.rgb >> 16), @intCast((m.rgb >> 8) & 0xff), @intCast(m.rgb & 0xff));
    return null;
}

/// A program tile: a solid colour with a white symbol, so git, vim, docker, node and the rest read apart at 28 points.
/// A program with no colour keeps the quiet tile.
pub fn program(symbol_name: [:0]const u8, cx: f64, cy: f64, size: f64, pal: theme.Palette) void {
    const fill = programFill(symbol_name) orelse return symbol(symbol_name, cx, cy, size, pal);
    draw.fillRound(.{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size }, size * 0.27, fill, 1);
    draw.symbolAt(symbol_name, cx, cy, size * 0.5, look.weight.semibold, theme.Color.rgb(0xff, 0xff, 0xff), 1);
}

/// The shell tile: a fixed dark tile with a mint ">" and a drawn cursor bar, a prompt that stays crisp at any size.
/// With "Number the first nine tabs" it shows the number instead.
pub fn shell(cx: f64, cy: f64, size: f64, number: u8) void {
    draw.fillRound(.{ .x = cx - size / 2, .y = cy - size / 2, .w = size, .h = size }, size * 0.27, theme.Color.rgb(0x1d, 0x24, 0x33), 1);
    const mint = theme.Color.rgb(0x7e, 0xe0, 0xb5);
    if (number > 0 and number < 10) {
        const s = [1]u8{'0' + number};
        const w = draw.textWidth(&s, size * 0.55, .semibold);
        return draw.textMid(&s, cx - w / 2, cy, w + 2, size * 0.55, mint, .semibold);
    }
    draw.symbolAt("chevron.right", cx - size * 0.11, cy - size * 0.02, size * 0.34, look.weight.bold, mint, 1);
    draw.fillCapsule(.{ .x = cx + size * 0.04, .y = cy + size * 0.11, .w = size * 0.22, .h = @max(1.5, size * 0.07) }, mint, 1);
}

test "program tiles are coloured by symbol and unknown symbols stay quiet" {
    try std.testing.expect(programFill("arrow.triangle.branch") != null);
    try std.testing.expect(programFill("terminal.fill") == null);
    const white = theme.Color.rgb(0xff, 0xff, 0xff);
    for ([_][]const u8{ "square.and.pencil", "shippingbox", "arrow.triangle.branch", "hexagon", "hammer", "cylinder" }) |n| {
        try std.testing.expect((white.relativeLuminance() + 0.05) / (programFill(n).?.relativeLuminance() + 0.05) >= 3.0);
    }
}

test "white reads on every brand fill at 3:1" {
    const white = theme.Color.rgb(0xff, 0xff, 0xff);
    for ([_]Kind{ .claude, .kiro, .codex, .other }) |k| {
        const f = brandFill(k);
        const hi = white.relativeLuminance();
        const lo = f.relativeLuminance();
        try std.testing.expect((hi + 0.05) / (lo + 0.05) >= 3.0);
    }
}
