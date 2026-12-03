//! Sidebar colors derived from the terminal theme. The formulas are the reference design's
//! (MIT). The inputs come from the loaded
//! Ghostty config (runtime.themeColors), never from a second theme-file parser.
const std = @import("std");

pub const Color = struct {
    r: f64,
    g: f64,
    b: f64,

    pub fn rgb(r: u8, g: u8, b: u8) Color {
        return .{ .r = @as(f64, @floatFromInt(r)) / 255, .g = @as(f64, @floatFromInt(g)) / 255, .b = @as(f64, @floatFromInt(b)) / 255 };
    }

    /// NSColor blended(withFraction:of:) in sRGB components.
    pub fn mix(self: Color, f: f64, other: Color) Color {
        return .{ .r = self.r + (other.r - self.r) * f, .g = self.g + (other.g - self.g) * f, .b = self.b + (other.b - self.b) * f };
    }

    /// WCAG relative luminance.
    pub fn relativeLuminance(self: Color) f64 {
        return 0.2126 * lin(self.r) + 0.7152 * lin(self.g) + 0.0722 * lin(self.b);
    }

    /// The reference design's light or dark test: gamma-encoded luminance.
    pub fn luminance(self: Color) f64 {
        return 0.2126 * self.r + 0.7152 * self.g + 0.0722 * self.b;
    }

    pub fn hex(self: Color, buf: *[7]u8) []const u8 {
        return std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}", .{ byte(self.r), byte(self.g), byte(self.b) }) catch unreachable;
    }

    fn byte(v: f64) u8 {
        return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
    }
};

fn lin(v: f64) f64 {
    return if (v <= 0.03928) v / 12.92 else std.math.pow(f64, (v + 0.055) / 1.055, 2.4);
}

fn ratio(a: Color, b: Color) f64 {
    const x = a.relativeLuminance();
    const y = b.relativeLuminance();
    return (@max(x, y) + 0.05) / (@min(x, y) + 0.05);
}

/// The color `start` of the way from bg to fg, moved toward fg until it reads at `contrast`.
fn readable(bg: Color, fg: Color, start: f64, contrast: f64) Color {
    var f = start;
    while (f < 1) : (f += 0.04) {
        const c = bg.mix(f, fg);
        if (ratio(c, bg) >= contrast) return c;
    }
    return fg;
}

pub const Palette = struct {
    background: Color,
    surface: Color,
    surface_hover: Color,
    surface_raised: Color,
    text: Color,
    secondary: Color,
    tertiary: Color,
    danger: Color,
    accent: Color,
    is_light: bool,
    /// The reference design's `Roles` (Appearance.swift:62-71): each from a plain ANSI colour of the theme.
    success: Color,
    warning: Color,
    keyword: Color,
    type_: Color,
    string: Color,
    number: Color,
    comment: Color,
    /// Group colours in the fixed order blue, teal, green, sand, orange, rose, violet, grey (A6).
    group: [8]Color,

    /// `ansi` is the theme's 256-color palette; only 1, 4 and 12 are read here.
    pub fn derive(bg: Color, fg: Color, ansi: []const Color) Palette {
        const light = bg.luminance() > 0.5;
        // Bright ANSI colours on dark themes, the plain ones on light themes.
        const o: usize = if (light) 0 else 8;
        const secondary = readable(bg, fg, 0.62, 4.5);
        return .{
            .group = .{ ansi[4 + o], ansi[6 + o], ansi[2 + o], ansi[3 + o], ansi[1 + o].mix(0.5, ansi[3 + o]), ansi[1 + o], ansi[5 + o], secondary },
            .background = bg,
            .surface = bg.mix(0.05, fg),
            .surface_hover = bg.mix(0.09, fg),
            .surface_raised = bg.mix(0.14, fg),
            .text = fg,
            .secondary = secondary,
            .tertiary = readable(bg, fg, 0.5, 4.0),
            .danger = ansi[1],
            // the reference design takes ANSI 12 else 4; Ghostty's palette always has both.
            .accent = ansi[12],
            .is_light = light,
            .success = ansi[2],
            .warning = ansi[3],
            .keyword = ansi[5],
            .type_ = ansi[6],
            .string = ansi[2],
            .number = ansi[3],
            .comment = readable(bg, fg, 0.42, 3.0),
        };
    }
};

test "violet-reverie derives the expected sidebar colors" {
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0, 0, 0);
    ansi[1] = Color.rgb(0xe0, 0x4a, 0x6c);
    ansi[12] = Color.rgb(0x84, 0x85, 0xe1);
    const p = Palette.derive(Color.rgb(0x12, 0x0e, 0x1c), Color.rgb(0xd5, 0xce, 0xe6), &ansi);
    var buf: [7]u8 = undefined;
    try std.testing.expectEqualStrings("#120e1c", p.background.hex(&buf));
    // 14% of the way from #120e1c to #d5cee6.
    try std.testing.expectEqualStrings("#2d2938", p.surface_raised.hex(&buf));
    try std.testing.expectEqualStrings("#8485e1", p.accent.hex(&buf));
    try std.testing.expect(!p.is_light);
    // Dark theme: the blue group is bright ANSI 12, the grey group is the secondary colour.
    try std.testing.expectEqualStrings("#8485e1", p.group[0].hex(&buf));
    try std.testing.expectEqualStrings(p.secondary.hex(&buf), p.group[7].hex(&buf));
    try std.testing.expect(ratio(p.secondary, p.background) >= 4.5);
    try std.testing.expect(ratio(p.tertiary, p.background) >= 4.0);
}

test "syntax roles come from the plain ANSI colours" {
    var ansi: [16]Color = undefined;
    for (&ansi, 0..) |*c, i| c.* = Color.rgb(@intCast(i * 10), 0, 0);
    const p = Palette.derive(Color.rgb(0, 0, 0), Color.rgb(0xff, 0xff, 0xff), &ansi);
    try std.testing.expectEqual(ansi[5].r, p.keyword.r);
    try std.testing.expectEqual(ansi[6].r, p.type_.r);
    try std.testing.expectEqual(ansi[2].r, p.string.r);
    try std.testing.expectEqual(ansi[3].r, p.warning.r);
    try std.testing.expect(ratio(p.comment, p.background) >= 3.0);
}

test "a light background is light" {
    var ansi: [16]Color = undefined;
    for (&ansi) |*c| c.* = Color.rgb(0x80, 0x80, 0x80);
    const p = Palette.derive(Color.rgb(0xfa, 0xfa, 0xfa), Color.rgb(0x20, 0x20, 0x20), &ansi);
    try std.testing.expect(p.is_light);
    try std.testing.expect(ratio(p.secondary, p.background) >= 4.5);
}
